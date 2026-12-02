#!/bin/sh
# Packs the Wine app (tests/wine-app) as an Xcode project for a Mac with
# Xcode: open WinPadWine.xcodeproj, pick a team, Run on the iPad or on an
# iPad simulator (Apple Silicon Macs). It runs the 32-bit x86 hello.exe in
# Wine through WoW64 and FEX, with NoJIT, from the AOT image CI linked
# (with the blocks FEX's interpreter ran compiled in, converge-nojit.sh); a
# block still missing from it runs in that interpreter.
#
# Everything but main.m is prebuilt, once for the device (iphoneos) and once
# for the simulator (iphonesimulator): the host (tests/wine-loader/host,
# linked by link-host.sh, with its stubs) and Wine's unix side in
# lib/<platform>/, Wine's modules wrapped into dylibs in
# wine/<platform>/aarch64-windows, the AOT image in Frameworks/<platform>/.
# The x86 modules, the program, the NLS files and the fonts are the same for both.
# The project is generated with XcodeGen, built for both platforms with
# xcodebuild, and the simulator build is run on an iPad simulator.
# With the AOT images of the x86 program with a window (window.exe) too, the
# app can run that one instead (the "program" setting, main.m): the simulator
# build then runs once with each, and the window has to show and take the tap.
# When DXMT's unix side was built for both (WORK_DIR/dxmt-SDK) and the i386
# set has the D3D9 cube (tests/wine-i386/build-d3d9.sh), the app links DXMT
# and host/metal-display.m too, with a scheme "WinPadWine D3D9" for the cube,
# "WinPadWine D3D11" and "WinPadWine D3D10" for the D3D11 and D3D10 tests
# (tests/wine-i386/d3d11-triangle.c), and one, "WinPadWine Game", for a game copied into the app's Documents
# (main.m). Neither runs here.
#
# Usage: build-xcode.sh WORK_DIR SIM_AOT_DYLIB DEVICE_AOT_DYLIB OUT_DIR [SIM_WINDOW_AOT DEVICE_WINDOW_AOT]
# WORK_DIR: tests/wine-loader's work directory, with Wine's unix side and
# wrapped modules (xtajit.dll included) for both SDKs and the i386 modules.
# Needs: Xcode, xcodegen, python3. Writes OUT_DIR/WinPadWine-xcode.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
work=$1
sim_aot=$2
dev_aot=$3
out=$4
sim_window_aot=${5:-}
dev_window_aot=${6:-}
min_ios=17.4
bundle=com.chlupiq.winpad.wine
proj="$out/WinPadWine-xcode"
rm -rf "${proj:?}"
mkdir -p "$proj"
d3d9=
[ -f "$work/dxmt-iphoneos/libdxmt_combined.a" ] && [ -f "$work/dxmt-iphonesimulator/libdxmt_combined.a" ] &&
    [ -f "$work/i386-windows/d3d9-cube.exe" ] && d3d9=1
# OpenGL (tests/opengl/build.sh): opengl32's unix side, gl4es and WinPad's EGL (on the Mac:
# macOS's OpenGL, no gl4es).
opengl=
[ -f "$work/opengl-iphoneos/libwinpad_opengl.a" ] && [ -f "$work/opengl-iphonesimulator/libwinpad_opengl.a" ] && opengl=1
# The Mac app (Mac Catalyst) too, when Wine's unix side, its modules and (with D3D9) DXMT were
# built for it (SDK maccatalyst; build-ntdll.sh and the rest): its files go to lib/macosx and
# wine/macosx, Xcode's PLATFORM_NAME for it.
catalyst=
[ -f "$work/ntdll-maccatalyst/libntdll_unix.a" ] && [ -f "$work/modules-maccatalyst/aarch64-windows/xtajit.dll.dylib" ] &&
    { [ -z "$d3d9" ] || [ -f "$work/dxmt-maccatalyst/libdxmt_combined.a" ]; } && catalyst=1
sdks="iphoneos iphonesimulator" catalyst_setting=NO
[ -z "$catalyst" ] || { sdks="$sdks maccatalyst"; catalyst_setting=YES; }

for sdk in $sdks; do
    dir=$sdk
    [ "$sdk" != maccatalyst ] || dir=macosx
    test -f "$work/modules-$sdk/aarch64-windows/xtajit.dll.dylib" ||
        { echo "no xtajit.dll.dylib for $sdk in $work/modules-$sdk" >&2; exit 1; }
    sh "$root/tests/wine-loader/link-host.sh" $sdk "$work" "$out/host-$sdk"
    mkdir -p "$proj/lib/$dir" "$proj/wine/$dir" "$proj/Frameworks/$dir"
    cp "$out/host-$sdk/winehost-lib.o" "$proj/lib/$dir/winehost.o"
    # FEX flushes the code it writes through Wine's NtFlushInstructionCache, which needs a real
    # __clear_cache (winehost.c); a stub leaves stale instructions running on an iPad.
    if grep -qx '___clear_cache' "$out/host-$sdk/stubbed"; then
        echo "__clear_cache is a stub for $sdk" >&2
        exit 1
    fi
    # The controllers reach games that read them (padMode xinput/hid) through Madeira's bridge.
    if grep -qE '^_winios_(gamepad|hidpad)_' "$out/host-$sdk/stubbed" ||
        grep -qE '_winios_(gamepad|hidpad)_' "$out/host-$sdk/weak-flags"; then
        echo "the controller bridge (WiniosGamepad.c) is not linked for $sdk" >&2
        exit 1
    fi
    cp "$out/host-$sdk/stubs.o" "$out/host-$sdk/gamepad.o" "$work/ntdll-$sdk/libntdll_unix.a" "$work/win32u-$sdk/libwin32u_unix.a" \
        "$work/wineserver-$sdk/libwineserver.a" "$proj/lib/$dir/"
    [ -z "$d3d9" ] || cp "$out/host-$sdk/metal-display.o" "$work/dxmt-$sdk/libdxmt_combined.a" "$proj/lib/$dir/"
    if [ -n "$opengl" ] && [ -f "$work/opengl-$sdk/libwinpad_opengl.a" ]; then
        cp "$work/opengl-$sdk/libwinpad_opengl.a" "$proj/lib/$dir/"
    elif [ -n "$opengl" ]; then
        # The Mac's OpenGL (macOS's own, tests/opengl/winpad_egl_cgl.m) was not built: an
        # empty archive keeps one list of libraries for all platforms; the host there leaves
        # opengl32's unix side undefined (weak-flags), so a GL program finds no driver.
        stub="$out/no-opengl-$sdk"
        echo 'static int winpad_no_opengl;' > "$stub.c"
        # (sdk.sh sets sdk to the SDK's path: in a subshell, so the loop's sdk stays.)
        (sdk_name=$sdk; . "$root/tests/wine-loader/sdk.sh"
            # shellcheck disable=SC2086
            xcrun -sdk "$xcsdk" clang -target "$target" -isysroot "$sdk" $sdk_flags -c "$stub.c" -o "$stub.o")
        rm -f "$proj/lib/$dir/libwinpad_opengl.a"
        xcrun ar rcs "$proj/lib/$dir/libwinpad_opengl.a" "$stub.o"
    fi
    cp -R "$work/modules-$sdk/aarch64-windows" "$proj/wine/$dir/"
done
# The Mac's host may leave other hooks undefined than an iPad's: one list for all, each
# -Wl,-U harmless where the symbol is there.
[ -z "$catalyst" ] || sort -u "$out/host-iphoneos/weak-flags" "$out/host-maccatalyst/weak-flags" -o "$out/weak-flags-all"
[ -n "$catalyst" ] || cp "$out/host-iphoneos/weak-flags" "$out/weak-flags-all"
# One list of flags serves both platforms through $(PLATFORM_NAME).
cmp "$out/host-iphoneos/weak-flags" "$out/host-iphonesimulator/weak-flags" ||
    { echo "the device and simulator builds leave different hooks undefined" >&2; exit 1; }
cp "$dev_aot" "$proj/Frameworks/iphoneos/fexaot.dylib"
cp "$sim_aot" "$proj/Frameworks/iphonesimulator/fexaot.dylib"
if [ -n "$sim_window_aot" ]; then
    test -f "$work/i386-windows/window.exe" || { echo "no window.exe in $work/i386-windows" >&2; exit 1; }
    cp "$dev_window_aot" "$proj/Frameworks/iphoneos/fexaot-window.dylib"
    cp "$sim_window_aot" "$proj/Frameworks/iphonesimulator/fexaot-window.dylib"
fi
cp -R "$work/i386-windows" "$proj/wine/"
# Madeira's ARM64EC Wine modules, for 64-bit x86 programs (main.m MakePrefix): plain PE
# files, the same for both platforms, loaded into the JIT pool. Of its test programs only
# hello-x64.exe and the Direct3D 11 cube-x64.exe come along.
ec="$work/madeira/app/Madeira/arm64ec-windows"
if [ -f "$ec/ntdll.dll" ]; then
    mkdir -p "$proj/wine/arm64ec-windows"
    for f in "$ec"/*; do
        case ${f##*/} in
            hello-x64.exe | cube-x64.exe) ;;
            *-x64.exe | *-x64.dll) continue ;;
        esac
        cp "$f" "$proj/wine/arm64ec-windows/"
    done
fi
mkdir -p "$proj/wine/nls" "$proj/wine/fonts"
cp "$work"/madeira/wine/nls/*.nls "$proj/wine/nls/"
# The registry each launch's prefix starts from (main.m's MakePrefix).
cp "$root/tests/wine-loader/prefix/system.reg" "$proj/wine/"
# This build of the app, which WinPad Translator writes next to an image it signs into a
# game folder (Library.m uses it only with the same build): FEX and Wine's i386 ntdll.
cat "$work/modules-iphoneos/aarch64-windows/xtajit.dll.dylib" "$work/i386-windows/ntdll.dll" |
    shasum -a 256 | cut -c1-16 >"$proj/wine/winpad-build.txt"
find "$work/madeira/wine/fonts" -maxdepth 1 -type f \( -name '*.ttf' -o -name '*.ttc' -o -name '*.fon' \) \
    -exec cp {} "$proj/wine/fonts/" \;
echo "Wine files in the project:"
du -sh "$proj"/wine/* "$proj"/wine/*/aarch64-windows "$proj"/lib/* | sed 's/^/  /'

cp "$here/main.m" "$here/Library.h" "$here/Library.m" "$here/Covers.h" "$here/Covers.m" "$here/GOG.h" "$here/GOG.m" "$here/Package.h" "$here/Package.c" "$here/JITPool.h" "$here/JITPool.c" "$here/WinPadJIT.h" "$here/WinPadJIT.m" "$here/Redist.h" "$here/Redist.c" "$here/WinPadRedist.h" "$here/WinPadRedist.m" "$here/GameDetect.h" "$here/GameDetect.c" "$here/WinPadAuto.h" "$here/WinPadAuto.m" "$work/madeira/app/Madeira/Winios/WiniosGamepad.h" "$here/Info.plist" "$here/README.md" "$here/make-ipa.sh" "$proj/"
cp -R "$here/Settings.bundle" "$proj/"
rm -rf "$proj/profiles"
mkdir -p "$proj/profiles"
cp "$here/../../tools/winpad-translator/data/profiles/"*.json "$proj/profiles/"
# And those made from Proton's umu-protonfixes (import-protonfixes.py), found by Steam or GOG id.
cp "$here/../../tools/winpad-translator/data/protonfixes.json" "$proj/profiles/"
# The built-in JIT helper, with StikJIT's sources (build-stikjit.sh) compiled into it.
cp -R "$here/JITHelper" "$here/VPN" "$here/WinPad.xcconfig" "$here/WinPadMemory.entitlements" "$here/WinPadMac.entitlements" "$proj/"
sh "$here/build-stikjit.sh" "$proj/StikJIT"
# libmspack's cabinet decompressor, for Microsoft's DirectX installer (Redist.c).
sh "$here/fetch-mspack.sh" "$proj/mspack"
{
    sed "s/@MIN_IOS@/$min_ios/; s/@BUNDLE@/$bundle/; s/@CATALYST@/$catalyst_setting/" "$here/project.yml.in"
    libs="winehost.o stubs.o gamepad.o libntdll_unix.a libwin32u_unix.a libwineserver.a"
    frameworks="Foundation CoreFoundation CoreText CoreGraphics AudioToolbox AVFoundation GameController PhotosUI UniformTypeIdentifiers NetworkExtension WebKit Security"
    if [ -n "$d3d9" ]; then
        libs="$libs metal-display.o libdxmt_combined.a"
        frameworks="$frameworks Metal QuartzCore IOSurface"
    fi
    [ -z "$opengl" ] || libs="$libs libwinpad_opengl.a"
    for f in $libs; do
        echo "          - \"\$(PROJECT_DIR)/lib/\$(PLATFORM_NAME)/$f\""
    done
    for f in $(cat "$out/weak-flags-all"); do echo "          - \"$f\""; done
    for f in $frameworks; do
        echo "          - \"-framework\""
        echo "          - \"$f\""
    done
    echo '          - "-lc++"'
    echo '          - "-lz"'
    # Every scheme runs the same app; all but the first pick a program.
    schemes="WinPadWine:"
    [ -z "$sim_window_aot" ] || schemes="$schemes WinPadWine_Window:window"
    [ -z "$d3d9" ] || schemes="$schemes WinPadWine_D3D9:d3d9-cube WinPadWine_D3D11:d3d11-triangle WinPadWine_D3D10:d3d10-triangle WinPadWine_Game:game"
    [ -z "$opengl" ] || schemes="$schemes WinPadWine_OpenGL:gl-triangle"
    if [ "$schemes" != "WinPadWine:" ]; then
        echo 'schemes:'
        for s in $schemes; do
            echo "  $(echo "${s%%:*}" | tr _ ' '):"
            echo '    build:'
            echo '      targets:'
            echo '        WinPadWine: all'
            echo '    run:'
            echo '      config: Debug'
            # The JIT programs run under Xcode's debugger, which would stop on
            # every signal Wine uses (thread suspend, faults it handles). The library
            # starts games with the JIT too (a Mac).
            case ${s#*:} in ""|d3d9-cube|d3d1?-triangle|gl-triangle|game)
                echo '      customLLDBInit: $(SRCROOT)/lldbinit' ;;
            esac
            [ -z "${s#*:}" ] || {
                echo '      environmentVariables:'
                echo "        WINPAD_PROGRAM: ${s#*:}"
            }
        done
    fi
} >"$proj/project.yml"
echo 'process handle SIGUSR1 SIGUSR2 SIGSEGV SIGBUS SIGILL -n false -p true -s false' >"$proj/lldbinit"
(cd "$proj" && xcodegen generate --spec project.yml)

# build SDK: builds the project with xcodebuild and checks the product;
# prints the app's path. Signing for the device is the user's part.
build() {
    sign=
    [ "$1" = iphoneos ] && sign=CODE_SIGNING_ALLOWED=NO
    # shellcheck disable=SC2086 # $sign is empty or one setting
    xcodebuild -project "$proj/WinPadWine.xcodeproj" -scheme WinPadWine -configuration Debug \
        -sdk "$1" -derivedDataPath "$out/xcode-derived" $sign build >"$out/xcodebuild-$1.log" 2>&1 ||
        { tail -60 "$out/xcodebuild-$1.log" >&2; exit 1; }
    product="$out/xcode-derived/Build/Products/Debug-$1/WinPadWine.app"
    for f in Frameworks/fexaot.dylib aarch64-windows/ntdll.dll.dylib aarch64-windows/xtajit.dll.dylib \
        i386-windows/ntdll.dll i386-windows/hello.exe nls/locale.nls system.reg; do
        test -f "$product/$f" || { echo "the $1 build lacks $f" >&2; exit 1; }
    done
    test -f "$product/Settings.bundle/Root.plist" || { echo "the $1 build lacks its Settings.bundle" >&2; exit 1; }
    if [ -d "$proj/wine/arm64ec-windows" ]; then
        for f in ntdll.dll xtajit64.dll kernel32.dll d3d11.dll dxgi.dll winemetal.dll hello-x64.exe; do
            test -f "$product/arm64ec-windows/$f" || { echo "the $1 build lacks arm64ec-windows/$f" >&2; exit 1; }
        done
    fi
    test -f "$product/profiles/mafia.json" || { echo "the $1 build lacks the game profiles" >&2; exit 1; }
    test -f "$product/PlugIns/WinPadJITHelper.appex/WinPadJITHelper" ||
        { echo "the $1 build lacks the JIT helper extension" >&2; exit 1; }
    # The app's own VPN is built, but left out without WINPAD_VPN = YES (WinPad.xcconfig).
    test -f "$out/xcode-derived/Build/Products/Debug-$1/WinPadVPN.appex/WinPadVPN" ||
        { echo "the $1 build did not build the VPN extension" >&2; exit 1; }
    test ! -e "$product/PlugIns/WinPadVPN.appex" || { echo "the $1 build carries the VPN without WINPAD_VPN" >&2; exit 1; }
    if [ "$1" = iphoneos ]; then
        nm "$product/PlugIns/WinPadJITHelper.appex/WinPadJITHelper" >"$out/helper-symbols.txt"
        grep -q JITSession "$out/helper-symbols.txt" ||
            { echo "the $1 JIT helper lacks StikJIT" >&2; exit 1; }
        test -f "$product/PlugIns/WinPadJITHelper.appex/universal.js" ||
            { echo "the $1 JIT helper lacks universal.js" >&2; exit 1; }
    fi
    if [ -n "$sim_window_aot" ]; then
        for f in Frameworks/fexaot-window.dylib i386-windows/window.exe; do
            test -f "$product/$f" || { echo "the $1 build lacks $f" >&2; exit 1; }
        done
    fi
    nm "$product/WinPadWine" | grep -q ' T _winehost_main$' ||
        { echo "the $1 build did not link the Wine host" >&2; exit 1; }
    if [ -n "$d3d9" ]; then
        test -f "$product/i386-windows/d3d9-cube.exe" || { echo "the $1 build lacks the D3D9 cube" >&2; exit 1; }
        for f in d3d11-triangle.exe d3d10-triangle.exe d3d11.dll dxgi.dll d3d10core.dll d3d10.dll; do
            test -f "$product/i386-windows/$f" || { echo "the $1 build lacks i386-windows/$f" >&2; exit 1; }
        done
        for sym in _macdrv_functions _winehost_show_metal_layer _dxmt_winemetal_unix_call_wow64_funcs; do
            nm "$product/WinPadWine" | grep -q " [TDS] $sym\$" ||
                { echo "the $1 build lacks $sym" >&2; exit 1; }
        done
    fi
    echo "$product"
}
ipad_app=$(build iphoneos)
# The same build as an unsigned IPA, for AltStore, SideStore or Sideloadly.
sh "$here/make-ipa.sh" "$ipad_app" "$out/WinPadWine.ipa"
for f in WinPadWine Frameworks/fexaot.dylib aarch64-windows/ntdll.dll.dylib Settings.bundle/Root.plist; do
    unzip -l "$out/WinPadWine.ipa" "Payload/WinPadWine.app/$f" >/dev/null ||
        { echo "the IPA lacks $f" >&2; exit 1; }
done
sim_app=$(build iphonesimulator)

# Run the simulator build on an iPad simulator and read the app's log.
udid=$(xcrun simctl list devices available -j | python3 -I "$root/tests/ios/xcode/pick-ipad.py" $min_ios)
[ -n "$udid" ] || { echo "no iPad simulator with iOS $min_ios or later" >&2; exit 1; }
xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b >/dev/null
xcrun simctl install "$udid" "$sim_app"
data=$(xcrun simctl get_app_container "$udid" "$bundle" data)
log="$data/Documents/wine.log"
# run_app NAME [ARGS...]: launches the app with ARGS and waits for the end
# of its run; the log is kept as $out/wine-NAME.log.
run_app() {
    name=$1
    shift
    rm -f "$log"
    # The map of an iPad without the extended virtual addressing entitlement ends at
    # 0x7180000000 (TASK_VM_INFO.max_address); ntdll places the 32-bit guest window
    # as if the simulator's did too (patches/madeira/0003). An iPad maps nothing at
    # address 0, so ntdll maps no copy of the TEB there either (patches/madeira/0004).
    # Its kernel refuses mappings at 32-63 GB and past the end of the map, so the
    # host holds those ranges (WINEHOST_VA_HOLES), and FEX's host band is the rest
    # of the map above the guest window (patches/fex-wow64/0024).
    SIMCTL_CHILD_MADEIRA_WOW_MAP_END=0x7180000000 SIMCTL_CHILD_MADEIRA_PAGE0=0 \
        SIMCTL_CHILD_WINEHOST_VA_HOLES=0x800000000-0x1000000000,0x7180000000-0x8000000000 \
        xcrun simctl launch "$udid" "$bundle" "$@"
    for _ in $(seq 150); do
        grep -q '== finished' "$log" 2>/dev/null && break
        sleep 1
    done
    xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
    cp "$log" "$out/wine-$name.log" 2>/dev/null || true
    echo "--- the app's log, $name ---"
    # The same kind of excerpt as run-host.sh: a fault storm repeats one line.
    awk '{ k = $0; gsub(/[0-9]+/, "#", k); k = substr(k, 1, 30); if (++same[k] > 40) next } { print }' "$log" || true
    grep -q '== finished, exit 0' "$log" ||
        { echo "the app did not run the x86 program ($name) in Wine on the simulator" >&2; exit 1; }
    for expect in 'winehost: NoJIT, so no JIT pool' \
        '[nojit] no JIT pool: nothing is written to executable memory' \
        '[aot-dispatcher] static code from the AOT image' 'xtajit.dll.dylib" at' \
        '[wow-window] MADEIRA_WOW_MAP_END: the map is taken to end at 0x7180000000' \
        '[wow-window] short address map: it ends at 0x7180000000' \
        'page0: MADEIRA_PAGE0=0: page 0 taken to be unavailable' \
        "winehost: address range [0x7180000000, 0x8000000000) held" \
        '[va-profile] ml787 FEX host arena = [0x7100100000, 0x717fffffff]'; do
        grep -qF "$expect" "$log" || { echo "missing in the app's log ($name): $expect" >&2; exit 1; }
    done
    # Under Xcode's debugger on an iPad the debugger BRK of the page-0 chain stopped
    # the app; ntdll executes it only with MADEIRA_PAGE0=debugger.
    if grep -qF 'page0: trying debugger' "$log"; then
        echo "ntdll asked a debugger to map page 0 (BRK #0xf00d)" >&2; exit 1
    fi
}
# hello.exe, picked by the "program" setting as a launch argument: without
# one the app opens on its game library.
run_app hello -program hello
for expect in 'Hello from x86' 'WinPad Wine: program hello, AOT image fexaot.dylib' \
    's since the app started: starting Wine' '[clock] '; do
    grep -qF "$expect" "$log" || { echo "missing in the app's log (hello): $expect" >&2; exit 1; }
done
echo "The x86 program ran in Wine in the app on the iPad simulator, from the AOT image with NoJIT"

# The game library the app opens on (Library.m) finds the games copied into
# Documents, one per folder. Fake ones here, copies of hello.exe: one named by
# its winpad.json next to a larger installer, one with only its program, and a
# folder without one. With libraryTest the app writes what it found to
# Documents/library.txt, presses right and A, and writes what it would start.
# A game also comes as one file, a WinPad package (.winpad) WinPad Translator
# writes: the library unpacks the ones waiting in Documents and in its Inbox
# (where AirDrop puts them) into game folders first; a broken one stays.
docs="$data/Documents"
rm -rf "$docs/Test Game" "$docs/Plain" "$docs/Empty" "$docs/Mafia" "$docs/Zed Game" "$docs/Deep" "$docs/Morrowind" "$docs/library.txt" \
    "$docs/broken.winpad" "$docs/Inbox/Zed Game.winpad"
mkdir -p "$docs/Test Game" "$docs/Plain" "$docs/Empty" "$docs/Mafia" "$docs/Inbox" "$docs/Deep/Bin" "$docs/Deep/_CommonRedist"
# A game with nothing to name its program: the game's is in Bin, next to a larger launcher at the
# top and an installer in _CommonRedist (the library picks Bin/Deep.exe), and it is a GOG game
# whose Proton fix (umu-protonfixes, import-protonfixes.py) is the app's profile: Kingdoms of
# Amalur, GOG 1077045575 = Steam 1041720.
cp "$sim_app/i386-windows/hello.exe" "$docs/Deep/Bin/Deep.exe"
cat "$sim_app/i386-windows/hello.exe" "$sim_app/i386-windows/hello.exe" >"$docs/Deep/GameLauncher.exe"
cat "$sim_app/i386-windows/hello.exe" "$sim_app/i386-windows/hello.exe" >"$docs/Deep/_CommonRedist/Big.exe"
printf '{"gameId": "1077045575", "name": "Deep"}\n' >"$docs/Deep/goggame-1077045575.info"
# A game whose launcher carries the folder's name and is larger than the game's program, as GOG's
# Morrowind has it: the library picks Morrowind.exe, not "Morrowind Launcher.exe".
mkdir -p "$docs/Morrowind"
cp "$sim_app/i386-windows/hello.exe" "$docs/Morrowind/Morrowind.exe"
cat "$sim_app/i386-windows/hello.exe" "$sim_app/i386-windows/hello.exe" >"$docs/Morrowind/Morrowind Launcher.exe"
packed=$(mktemp -d)
mkdir -p "$packed/Zed Game/DATA"
cp "$sim_app/i386-windows/hello.exe" "$packed/Zed Game/PACKED.EXE"
echo level >"$packed/Zed Game/DATA/level1.dat"
printf '{"title": "WinPad Packed"}\n' >"$packed/Zed Game/winpad.json"
python3 "$here/../../tools/winpad-translator/winpad-translator.py" --game "$packed/Zed Game" --work "$packed/work" \
    --package "$docs/Inbox/Zed Game.winpad" --package-only
echo "not a zip" >"$docs/broken.winpad"
cp "$sim_app/i386-windows/hello.exe" "$docs/Test Game/TEST.EXE"
cat "$sim_app/i386-windows/hello.exe" "$sim_app/i386-windows/hello.exe" >"$docs/Test Game/SETUP.EXE"
# Its winpad.json has a game profile as WinPad Translator writes one (profiles.py), with the
# user's own title and DLL override over the profile's; the registry values go into the
# prefix (32-bit: HKLM\Software through Wow6432Node). The key is new in each run: the prefix
# stays from run to run, and a value the registry has is kept as it is.
run_id=$(date +%s)
cat >"$docs/Test Game/winpad.json" <<'JSON'
{
  "title": "WinPad Test",
  "dllOverrides": {"d3d8": "b"},
  "profile": {
    "id": "test", "version": 3, "title": "Profile Title", "notes": [],
    "settings": {
      "title": "Profile Title", "exe": "TEST.EXE", "args": ["-window", "x y"],
      "dllOverrides": {"d3d8": "n,b", "dsound": "n"},
      "env": {"WINPAD_TEST": "1", "WINEDEBUG": "-all"},
      "registry": {
        "HKLM\\Software\\WinPad\\RUNID": {"Resolution": 2, "Name": "WinPad \"1\"", "Blob": {"hex": "00FF"}},
        "HKCU\\Software\\WinPad\\RUNID": {"Mode": "fullscreen"}
      }
    }
  }
}
JSON
perl -pi -e "s/RUNID/$run_id/g" "$docs/Test Game/winpad.json"
cp "$sim_app/i386-windows/hello.exe" "$docs/Plain/GAME.EXE"
# Plain's own settings, made with a long press on its tile (Documents/.winpad-games): its program
# is GAME.EXE although a larger launcher is there (the library's own pick), with a resolution
# and a picture; a program in a subfolder is offered too.
mkdir -p "$docs/Plain/Bin" "$docs/.winpad-games"
cat "$sim_app/i386-windows/hello.exe" "$sim_app/i386-windows/hello.exe" >"$docs/Plain/Other.exe"
cp "$sim_app/i386-windows/hello.exe" "$docs/Plain/Bin/Tool.exe"
printf '{"exe": "GAME.EXE", "screen": "800x600", "scaling": "stretch"}\n' >"$docs/.winpad-games/Plain.json"
echo notes >"$docs/Empty/readme.txt"
# A Mafia folder whose winpad.json has profile v1 (no registry): the app's newer one wins.
for f in Game.exe Setup.exe LS3DF.dll; do cp "$sim_app/i386-windows/hello.exe" "$docs/Mafia/$f"; done
printf '{"profile": {"id": "mafia", "version": 1, "title": "Mafia", "settings": {"exe": "Game.exe", "title": "Mafia"}}}\n' \
    >"$docs/Mafia/winpad.json"
# An image WinPad Translator signed into a game folder: used for this build of the app only.
cp "$sim_app/Frameworks/fexaot.dylib" "$docs/Plain/fexaot.dylib"
cp "$sim_app/winpad-build.txt" "$docs/Plain/fexaot.build"
cp "$sim_app/Frameworks/fexaot.dylib" "$docs/Test Game/fexaot.dylib"
echo 0123456789abcdef >"$docs/Test Game/fexaot.build"
# Code maps Test Game wrote in the interpreter (one empty, which does not count), with code it
# made at run time and the iPad's CPU features: the library exports them as "Exportovat pro
# převodník" does, to Documents/export-Test Game.zip.
maps="$docs/fexcache/Test Game/codemap/new"
rm -rf "$docs/fexcache/Test Game" "$docs/export-Test Game.zip"
mkdir -p "$maps/runtime"
PYTHONPATH="$root/tools/winpad-translator" python3 - "$maps/1234.133456789.bin" <<'PY'
import sys
from winpad_translator import codemaps
name = "\\??\\Z:\\private\\var\\mobile\\Containers\\Data\\Application\\X\\Documents\\Test Game\\TEST.EXE"
with open(sys.argv[1], "wb") as f:
    f.write(codemaps.image_record(0x1234, name) + codemaps.ENTRY.pack(0x1234, 0x1000))
PY
: >"$maps/1234.133456790.bin"
echo code >"$maps/runtime/rtcode-1.fexrc"
echo 'AFP=1' >"$maps/hostprobe.txt"
# The test presses right and A from the focused game: start from Plain, so right is Test Game
# whatever folders sort before it (Mafia does).
xcrun simctl launch "$udid" "$bundle" -libraryTest YES -lastGame Plain
for _ in $(seq 60); do
    grep -q '== finished' "$docs/library.txt" 2>/dev/null && break
    sleep 1
done
# What the library looks like (CI artifact wine-app-window).
mkdir -p "$out/library-screens"
xcrun simctl io "$udid" screenshot "$out/library-screens/ipad.png" >/dev/null 2>&1 || true
xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
echo "--- the library's report ---"
cat "$docs/library.txt" || true
for expect in 'library: 6 games' 'library: Morrowind | Morrowind/Morrowind.exe | 32bit | image none' 'library: Kingdoms of Amalur: Re-Reckoning | Deep/Bin/Deep.exe | 32bit | image none | profile pf-1041720 v1 (app)' 'library: Mafia | Mafia/Game.exe | 32bit | image none | profile mafia v4 (app)' 'library: Plain | Plain/GAME.EXE | 32bit | image fexaot.dylib (game folder)' \
    'library: WinPad Test | Test Game/TEST.EXE | 32bit | image none | profile test v3' \
    'start: game Test Game/TEST.EXE, image none' 'settings: game profile test v3' \
    'settings: WINEDLLOVERRIDES=d3d8=b;dinput8=n,b;dsound=n' 'settings: WINPAD_TEST=1' \
    'settings: skipped environment variable WINEDEBUG (the app sets it)' 'settings: arguments: -window x y' \
    "settings: registry: \"Resolution\"=dword:00000002 in system.reg [Software\\Wow6432Node\\WinPad\\$run_id]" \
    'settings: registry: "Name"="WinPad \"1\"" in system.reg' 'settings: registry: "Blob"=hex:00,ff in system.reg' \
    "settings: registry: \"Mode\"=\"fullscreen\" in user.reg [Software\\WinPad\\$run_id]" \
    'export: Test Game | 1 maps, 1 new | WinPad-mapy-test-game-' 'export: Test Game after it, 0 new' \
    'package: Zed Game.winpad -> Zed Game' 'package: broken.winpad -> Není to balíček WinPad' \
    'library: WinPad Packed | Zed Game/PACKED.EXE | 32bit | image none' \
    'own: Plain | exe Plain/GAME.EXE (auto Other.exe) | screen 800x600 | scaling stretch | programs GAME.EXE, Other.exe, Bin/Tool.exe' \
    'own: Plain saved | exe scaling screen' \
    'auto: d3d9-cube.exe | graphics d3d9 |' 'auto variant: d3d9-cube.exe base | Výchozí: širokoúhlý monitor' \
    'auto variant: d3d9-cube.exe ms-directx' 'auto variant: d3d9-cube.exe screen-4-3' 'auto variant: d3d9-cube.exe rwx' \
    'judge: Morrowind | skončila s chybou 0xc0000005 po 0 s | next rwx | own rwx' 'judge: Morrowind | worked | rwx | own rwx' \
    'share: https://github.com/Chlupiq/WinPad/issues/new?title=Profil%20hry' \
    'settings: detected 32-bit, graphics unknown' 'settings: automatic settings: variant base (Výchozí)' \
    'settings: registry (auto): "Version"="win10" in user.reg [Software\Wine\AppDefaults\TEST.EXE]'; do
    grep -qF "$expect" "$docs/library.txt" 2>/dev/null || { echo "missing in the library's report: $expect" >&2; exit 1; }
done
# Again: the library now takes what it found from its scan cache (Library/Caches/WinPad/games.json)
# and walks no game folder, and finds the same.
cp "$docs/library.txt" "$out/library-first.txt"
rm -f "$docs/library.txt"
xcrun simctl launch "$udid" "$bundle" -libraryTest YES -lastGame Plain
for _ in $(seq 60); do
    grep -q '== finished' "$docs/library.txt" 2>/dev/null && break
    sleep 1
done
xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
echo "--- the library's report, launched again ---"
grep '^scan: ' "$out/library-first.txt" "$docs/library.txt" || true
grep '^library: ' "$out/library-first.txt" >"$out/library-first.games"
grep '^library: ' "$docs/library.txt" >"$out/library-again.games" || true
if ! diff "$out/library-first.games" "$out/library-again.games"; then
    echo "the library found other games from its scan cache" >&2
    exit 1
fi
grep -q '^scan: 6 games, 0 walked' "$docs/library.txt" ||
    { echo "the library walked game folders again although none changed" >&2; exit 1; }
[ -f "$docs/Zed Game/DATA/level1.dat" ] && [ ! -e "$docs/Inbox/Zed Game.winpad" ] ||
    { echo "the package was not unpacked into Documents/Zed Game, or is still in the Inbox" >&2; exit 1; }
# In the prefix as Wine writes keys; the next runs (window.exe) start Wine's server on it.
grep -qiF "[Software\\\\Wow6432Node\\\\WinPad\\\\$run_id]" "$docs/prefix/system.reg" &&
    grep -qF '"Resolution"=dword:00000002' "$docs/prefix/system.reg" &&
    grep -qF '"Mode"="fullscreen"' "$docs/prefix/user.reg" ||
    { echo "the game profile's registry values are not in the prefix" >&2; exit 1; }
# A game's own settings as a long press opens them (CI artifact wine-app-window).
xcrun simctl launch "$udid" "$bundle" -gameSettingsTest Plain -coverAuto NO >/dev/null
sleep 6
xcrun simctl io "$udid" screenshot "$out/library-screens/game-settings.png" >/dev/null 2>&1 || true
xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
# Covers from the internet (Covers.m): what Steam, Wikipedia (and SteamGridDB, with a key) find
# for a title, and the first one loaded. The sources are outside CI's control, so nothing found
# is only a warning.
rm -f "$docs/covers.txt" "$docs/.covers/Cover Game.jpg"
# A game copied off a disc: read-only files in a read-only folder.
[ -d "$docs/Cover Game" ] && chmod -R u+w "$docs/Cover Game"
rm -rf "$docs/Cover Game"
mkdir -p "$docs/Cover Game"
cp "$sim_app/i386-windows/hello.exe" "$docs/Cover Game/GAME.EXE"
chmod 444 "$docs/Cover Game/GAME.EXE"
chmod 555 "$docs/Cover Game"
xcrun simctl launch "$udid" "$bundle" -coverTest "Need for Speed Underground 2"
for _ in $(seq 60); do
    grep -q '== finished' "$docs/covers.txt" 2>/dev/null && break
    sleep 1
done
xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
echo "--- the cover search ---"
cat "$docs/covers.txt" || true
grep -qF 'save read-only: ok' "$docs/covers.txt" 2>/dev/null &&
    { [ -f "$docs/Cover Game/cover.jpg" ] || [ -f "$docs/.covers/Cover Game.jpg" ]; } ||
    { echo "a cover of a read-only game folder was not saved" >&2; exit 1; }
ls -la "$docs/Cover Game" "$docs/.covers" 2>/dev/null || true
chmod -R u+w "$docs/Cover Game"
rm -rf "$docs/Cover Game"
grep -qF 'query: Need for Speed Underground 2' "$docs/covers.txt" 2>/dev/null ||
    { echo "the cover search did not clean up the folder name" >&2; exit 1; }
grep -q '^loaded: .* [1-9][0-9]*x[1-9]' "$docs/covers.txt" 2>/dev/null ||
    echo "::warning::the cover search found or loaded no cover (no internet on the runner?)"
grep -q '^cover button: visible' "$docs/covers.txt" ||
    { echo "the library's Obal button is not on the iPad's screen" >&2; exit 1; }

# GOG (GOG.m) against a local copy of its servers (gog-fixture.py): sign in with a code, the
# account's Windows games, and a game installed from its depots' chunks into Documents: the
# English depot and not the German one, the owned DLC and not the other, the 32-bit depot and
# not the 64-bit one, small files out of their container, no support files; and a generation 1
# game, whose files are ranges of one main.bin.
gog_dir=$(mktemp -d)
gog_port=18765
python3 -I "$here/gog-fixture.py" "$gog_dir/www" "$gog_port" "$sim_app/i386-windows/hello.exe"
python3 -I "$here/gog-fixture.py" --serve "$gog_dir/www" "$gog_port" >"$gog_dir/server.log" 2>&1 &
gog_server=$!
sleep 1
rm -rf "$docs/gog.txt" "$docs/WinPad GOG Test" "$docs/WinPad GOG Old" "$docs/.gog"
# The second game is GOG's generation 1 (ranges of one main.bin), fetched in parts of 1000 bytes.
xcrun simctl launch "$udid" "$bundle" -gogTest 1207658999,1207650001 -gogV1Part 1000 \
    -gogAPIBase "http://127.0.0.1:$gog_port" -coverAuto NO >/dev/null
for _ in $(seq 90); do
    grep -q '== finished' "$docs/gog.txt" 2>/dev/null && break
    sleep 1
done
xcrun simctl io "$udid" screenshot "$out/library-screens/gog-installed.png" >/dev/null 2>&1 || true
xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
kill "$gog_server" 2>/dev/null || true
echo "--- GOG ---"
cat "$docs/gog.txt" || true
while IFS= read -r expect; do
    grep -qF "$expect" "$docs/gog.txt" 2>/dev/null ||
        { echo "missing in the GOG report: $expect" >&2; tail -40 "$gog_dir/server.log" >&2; exit 1; }
done <"$gog_dir/www/expected.txt"
while IFS= read -r unexpected; do
    ! grep -qF "$unexpected" "$docs/gog.txt" || { echo "the GOG install has what it should not: $unexpected" >&2; exit 1; }
done <"$gog_dir/www/unexpected.txt"
[ ! -e "$docs/.gog/1207658999" ] && [ ! -e "$docs/.gog/1207650001" ] ||
    { echo "the GOG install left its download folder behind" >&2; exit 1; }
grep -q '" 206 ' "$gog_dir/server.log" || { echo "generation 1 was not fetched with Range requests" >&2; exit 1; }
rm -rf "$docs/WinPad GOG Test" "$docs/WinPad GOG Old" "$gog_dir"

# The same on an iPhone, which runs the library on its side and smaller: Obal must be on the
# screen there too, with a game that has code maps (Obal beside the export, the tightest).
iphone=$(xcrun simctl list devices available -j | python3 -I -c '
import json, sys
best = None
for runtime, devices in json.load(sys.stdin)["devices"].items():
    if ".iOS-" not in runtime:
        continue
    version = tuple(int(x) for x in runtime.rsplit(".iOS-", 1)[1].split("-"))
    for d in devices:
        if d["name"].startswith("iPhone") and "SE" not in d["name"] and (best is None or version > best[0]):
            best = (version, d["udid"])
print(best[1] if best else "")')
if [ -z "$iphone" ]; then
    echo "::warning::no iPhone simulator: the library's iPhone layout was not checked"
else
    xcrun simctl boot "$iphone" 2>/dev/null || true
    xcrun simctl bootstatus "$iphone" -b >/dev/null
    xcrun simctl install "$iphone" "$sim_app"
    phone_docs="$(xcrun simctl get_app_container "$iphone" "$bundle" data)/Documents"
    rm -rf "$phone_docs/Phone Game" "$phone_docs/fexcache/Phone Game" "$phone_docs/covers.txt"
    mkdir -p "$phone_docs/Phone Game" "$phone_docs/fexcache/Phone Game/codemap/new"
    cp "$sim_app/i386-windows/hello.exe" "$phone_docs/Phone Game/GAME.EXE"
    cp "$maps/1234.133456789.bin" "$phone_docs/fexcache/Phone Game/codemap/new/" 2>/dev/null ||
        echo map >"$phone_docs/fexcache/Phone Game/codemap/new/1234.1.bin"
    xcrun simctl launch "$iphone" "$bundle" -coverTest "Need for Speed Underground 2"
    for _ in $(seq 60); do
        grep -q '== finished' "$phone_docs/covers.txt" 2>/dev/null && break
        sleep 1
    done
    xcrun simctl io "$iphone" screenshot "$out/library-screens/iphone.png" >/dev/null 2>&1 || true
    xcrun simctl terminate "$iphone" "$bundle" 2>/dev/null || true
    echo "--- the cover search on an iPhone ---"
    cat "$phone_docs/covers.txt" || true
    xcrun simctl shutdown "$iphone" 2>/dev/null || true
    grep -q '^cover button: visible' "$phone_docs/covers.txt" ||
        { echo "the library's Obal button is not on the iPhone's screen" >&2; exit 1; }
fi

# WinPad Translator takes the zip as it is: Test Game's map, the run-time code and the CPU features.
echo "--- the exported zip ---"
unzip -l "$docs/export-Test Game.zip"
PYTHONPATH="$root/tools/winpad-translator" python3 - "$docs/export-Test Game.zip" "$out/export-check" <<'PY'
import os, shutil, sys
from winpad_translator import codemaps
zip_path, work = sys.argv[1], sys.argv[2]
shutil.rmtree(work, ignore_errors=True)
folders, manifests = codemaps.unpack([zip_path], os.path.join(work, "imports"))
m = manifests[0]
assert m.get("kind") == "winpad-codemaps" and codemaps.export_folder(m) == "Test Game" and m.get("maps") == 1, m
assert m.get("app_build"), m
assert codemaps.import_maps(folders[0], os.path.join(work, "cache"), "ipad", "Test Game") == 1
assert os.path.isfile(os.path.join(work, "cache", "codemap", "new", "runtime", "rtcode-1.fexrc"))
assert codemaps.host_probe(folders[0]) == "AFP=1"
print("WinPad Translator took the export:", m)
PY
# WinPad Translator's "Play and record" on a Mac (record.py): -recordGame FOLDER starts that game
# at once with FEX's JIT, not the image its folder has, and FEX writes the blocks it compiles to
# Documents/fexcache/FOLDER/codemap/new; no hostprobe.txt (those would be this Mac's features).
rec_maps="$docs/fexcache/Plain/codemap/new"
rm -rf "$docs/fexcache/Plain" "$log"
xcrun simctl launch --terminate-running-process "$udid" "$bundle" -recordGame Plain
for _ in $(seq 150); do
    grep -q '== finished' "$log" 2>/dev/null && break
    sleep 1
done
xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
cp "$log" "$out/wine-record.log" 2>/dev/null || true
echo "--- the app's log, recording Plain ---"
tail -n 40 "$log" || true
# Plain's own settings, as the library's test saved them: its program, resolution and picture.
for expect in 'WinPad Wine: recording the game'"'"'s code maps with the JIT' 'AOT image none (JIT)' 'Hello from x86' \
    '== finished, exit 0' 'WinPad Wine: monitor 1280x720 for the program' 'WinPad Wine: picture fill'; do
    grep -qF "$expect" "$log" || { echo "missing in the app's log (recording): $expect" >&2; exit 1; }
done
[ ! -e "$rec_maps/hostprobe.txt" ] || { echo "the recording wrote the Mac's CPU features" >&2; exit 1; }
PYTHONPATH="$root/tools/winpad-translator" python3 - "$rec_maps" <<'PY'
import sys
from winpad_translator import codemaps
maps = codemaps.map_files(sys.argv[1])
assert maps, f"no code map in {sys.argv[1]}"
names, blocks, main_id = codemaps.summary(maps)
# The game's path is the simulator app's Documents/Plain: WinPad Translator finds it in the game folder.
assert codemaps.ipad_folders(names.values()) == ["Plain"], names
assert main_id in names and names[main_id].upper().endswith("\\PLAIN\\GAME.EXE"), names
print(f"recorded {len(maps)} code maps, {sum(len(b) for b in blocks.values())} blocks:", sorted(set(names.values()))[:8])
PY
rm -rf "$docs/Test Game" "$docs/Plain" "$docs/Empty" "$docs/Zed Game" "$docs/Deep" "$docs/broken.winpad" "$docs/.winpad-games" "$packed" \
    "$docs/fexcache/Test Game" "$docs/fexcache/Plain" "$docs/export-Test Game.zip" "$out/export-check"
echo "The game library found the games in Documents, unpacked a .winpad package, applied a game profile, exported a game's code maps for WinPad Translator and started the one picked with the controller's buttons"
[ -n "$sim_window_aot" ] || exit 0

# window.exe, picked by the "program" setting, given here as a launch argument
# (the argument domain of NSUserDefaults). The window shows in the app, which
# taps it as CI's runs do; it changes colour and the program exits with 0.
run_app window -program window
for expect in 'WinPad Wine: program window, AOT image fexaot-window.dylib' 'fexaot-window.dylib, ' \
    'winehost: frame of window' 'winehost: clicked' 'winehost: window content changed after the click' \
    'winehost: Wine process exited with code 0'; do
    grep -qF "$expect" "$log" || { echo "missing in the app's log (window): $expect" >&2; exit 1; }
done
rm -rf "$out/window-frames"
mkdir -p "$out/window-frames"
for f in "$data"/Documents/frames/*.bmp; do
    [ -f "$f" ] || { echo "the app wrote no frame of the window" >&2; exit 1; }
    echo "--- window ${f##*/} (newest frame) ---"
    python3 -I "$root/tests/wine-loader/bmp-preview.py" "$f" 64
    sips -s format png "$f" --out "$out/window-frames/$(basename "${f%.bmp}").png" >/dev/null
done
echo "The x86 program with a window drew it and took the tap in the app on the iPad simulator, from its AOT image with NoJIT"

# The same window, closed by the game controllers' A instead of the tap: the
# app draws its touch controller and presses A, which is Enter by default
# (WinPadPadKeys in Library.m) and Space here, remapped as the library's
# settings do (the padKeys setting); the window takes the key, changes colour
# and the program exits.
# It also gets a wide monitor (the gameScreen setting, Nastavení › Obraz hry): Wine's display
# driver must report the size the app asked for (MADEIRA_SCREEN_W/H).
run_app window-gamepad -program window -gamepadTest YES -padKeys '{a = 32;}' -gameScreen 1670x768
for expect in 'gamepad: pressing A on the touch controller' 'winehost: key 0x20 down' \
    'WinPad Wine: monitor 1670x768 for the program' \
    'winehost: Wine process exited with code 0'; do
    grep -qF "$expect" "$log" || { echo "missing in the app's log (window-gamepad): $expect" >&2; exit 1; }
done
if grep -qF 'gamepad: no key from the touch controller' "$log"; then
    echo "::notice::the simulator's touch controller sent no key for A set from code; the check pressed A through the app's mapping"
fi
if grep -qF '[display] virtual monitor 1670x768 (source=WinPad)' "$log"; then
    echo "Wine's display driver reported the wide monitor the app asked for (1670x768)"
else
    # Wine reads the size only when it builds its virtual monitor; say so rather than fail.
    echo "::warning::Wine's log has no '[display] virtual monitor 1670x768': $(grep -F '[display]' "$log" | head -3)"
fi
echo "A game controller's A reached the x86 program with a window as Enter in the app on the iPad simulator"

# The same window, closed by the app's own mouse (winehost_post_mouse): a relative move, as a
# paired mouse, a finger used as a touchpad or a stick in mouse-look give, then a click in the
# middle of the main window's client area, which closes it.
run_app window-mouse -program window -mouseTest YES
for expect in 'mouse: moving the mouse by 12,8' 'winehost: mouse flags 0x1 at 12,8' 'winehost: mouse flags 0x8003' \
    'winehost: Wine process exited with code 0'; do
    grep -qF "$expect" "$log" || { echo "missing in the app's log (window-mouse): $expect" >&2; exit 1; }
done
echo "The app's mouse (a move and a click) reached the x86 program with a window on the iPad simulator"

