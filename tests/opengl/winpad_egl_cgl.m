/* WinPad's EGL for the Mac app (Mac Catalyst): what Wine's win32u (dlls/win32u/opengl.c, EGL
 * path, patches/wine/0004) needs to give a Windows program desktop OpenGL on a Mac.
 *
 * Mac Catalyst has no OpenGL ES (no OpenGLES.framework, so no gl4es as on an iPad,
 * winpad_egl.m), but a Catalyst process can open macOS's own OpenGL.framework: OpenGL 2.1 with
 * the compatibility features (the fixed function, glBegin/glEnd, display lists...) a game of the
 * Quake III era draws with, or 4.1 core. So:
 *
 *   - a context is a CGL context (legacy profile, or 4.1 core when one is asked for); the GL
 *     functions are OpenGL.framework's own, looked up with dlsym;
 *   - a surface (a window or a pbuffer) has no drawable from the system (CGL's pbuffers are gone
 *     on Apple silicon), so each context draws into a framebuffer object of its own for the
 *     surface: an RGBA8 and a packed depth 24 / stencil 8 renderbuffer. The program sees that
 *     framebuffer as framebuffer 0: glBindFramebuffer(0) binds it, glGetIntegerv answers 0 for
 *     it, and glDrawBuffer/glReadBuffer(GL_BACK...) become its colour attachment (wrappers
 *     below, which eglGetProcAddress hands out instead of the framework's functions);
 *   - eglSwapBuffers reads that framebuffer back into BGRA pixels; win32u (patches/wine/0004)
 *     puts them into the window with GDI, and the host shows the window as it shows every
 *     other one, as on an iPad.
 *
 * Win32u finds everything through winpad_egl_get_proc_address(); besides the EGL functions it
 * has winpadEGLSurfacePixels and winpadEGLSurfaceResize. Log lines start with "winpad-egl:".
 */
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int32_t EGLint;
typedef unsigned int EGLBoolean;
typedef unsigned int EGLenum;
typedef void *EGLDisplay, *EGLConfig, *EGLSurface, *EGLContext;
typedef intptr_t EGLAttrib;

#define EGL_FALSE 0
#define EGL_TRUE 1
#define EGL_SUCCESS 0x3000
#define EGL_BAD_ALLOC 0x3003
#define EGL_BAD_ATTRIBUTE 0x3004
#define EGL_BAD_CONFIG 0x3005
#define EGL_BAD_CONTEXT 0x3006
#define EGL_BAD_DISPLAY 0x3008
#define EGL_BAD_MATCH 0x3009
#define EGL_BAD_PARAMETER 0x300C
#define EGL_BAD_SURFACE 0x300D
#define EGL_BUFFER_SIZE 0x3020
#define EGL_ALPHA_SIZE 0x3021
#define EGL_BLUE_SIZE 0x3022
#define EGL_GREEN_SIZE 0x3023
#define EGL_RED_SIZE 0x3024
#define EGL_DEPTH_SIZE 0x3025
#define EGL_STENCIL_SIZE 0x3026
#define EGL_CONFIG_CAVEAT 0x3027
#define EGL_CONFIG_ID 0x3028
#define EGL_LEVEL 0x3029
#define EGL_MAX_PBUFFER_HEIGHT 0x302A
#define EGL_MAX_PBUFFER_PIXELS 0x302B
#define EGL_MAX_PBUFFER_WIDTH 0x302C
#define EGL_NATIVE_RENDERABLE 0x302D
#define EGL_NATIVE_VISUAL_ID 0x302E
#define EGL_NATIVE_VISUAL_TYPE 0x302F
#define EGL_SAMPLES 0x3031
#define EGL_SAMPLE_BUFFERS 0x3032
#define EGL_SURFACE_TYPE 0x3033
#define EGL_TRANSPARENT_TYPE 0x3034
#define EGL_NONE 0x3038
#define EGL_MIN_SWAP_INTERVAL 0x303B
#define EGL_MAX_SWAP_INTERVAL 0x303C
#define EGL_COLOR_BUFFER_TYPE 0x303F
#define EGL_RENDERABLE_TYPE 0x3040
#define EGL_CONFORMANT 0x3042
#define EGL_VENDOR 0x3053
#define EGL_VERSION 0x3054
#define EGL_EXTENSIONS 0x3055
#define EGL_HEIGHT 0x3056
#define EGL_WIDTH 0x3057
#define EGL_RENDER_BUFFER 0x3086
#define EGL_BACK_BUFFER 0x3084
#define EGL_CLIENT_APIS 0x308D
#define EGL_RGB_BUFFER 0x308E
#define EGL_OPENGL_ES_API 0x30A0
#define EGL_OPENGL_API 0x30A2
#define EGL_CONTEXT_MAJOR_VERSION 0x3098
#define EGL_CONTEXT_MINOR_VERSION 0x30FB
#define EGL_CONTEXT_FLAGS 0x30FC
#define EGL_CONTEXT_OPENGL_PROFILE_MASK 0x30FD
#define EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT 0x1
#define EGL_CONTEXT_OPENGL_NO_ERROR 0x31B3
#define EGL_PBUFFER_BIT 0x0001
#define EGL_WINDOW_BIT 0x0004
#define EGL_OPENGL_BIT 0x0008

typedef unsigned int GLenum, GLuint, GLbitfield;
typedef int GLint, GLsizei;
typedef unsigned char GLboolean;
#define GL_NONE 0
#define GL_FRONT_LEFT 0x0400
#define GL_FRONT_RIGHT 0x0401
#define GL_BACK_LEFT 0x0402
#define GL_BACK_RIGHT 0x0403
#define GL_FRONT 0x0404
#define GL_BACK 0x0405
#define GL_LEFT 0x0406
#define GL_RIGHT 0x0407
#define GL_FRONT_AND_BACK 0x0408
#define GL_DRAW_BUFFER 0x0C01
#define GL_READ_BUFFER 0x0C02
#define GL_DOUBLEBUFFER 0x0C32
#define GL_PACK_ROW_LENGTH 0x0D02
#define GL_PACK_SKIP_ROWS 0x0D03
#define GL_PACK_SKIP_PIXELS 0x0D04
#define GL_PACK_ALIGNMENT 0x0D05
#define GL_VENDOR 0x1F00
#define GL_RENDERER 0x1F01
#define GL_VERSION 0x1F02
#define GL_RGBA8 0x8058
#define GL_BGRA 0x80E1
#define GL_UNSIGNED_INT_8_8_8_8_REV 0x8367
#define GL_DEPTH24_STENCIL8 0x88F0
#define GL_PIXEL_PACK_BUFFER 0x88EB
#define GL_PIXEL_PACK_BUFFER_BINDING 0x88ED
#define GL_DRAW_BUFFER0 0x8825
#define GL_DRAW_FRAMEBUFFER_BINDING 0x8CA6
#define GL_RENDERBUFFER_BINDING 0x8CA7
#define GL_READ_FRAMEBUFFER 0x8CA8
#define GL_DRAW_FRAMEBUFFER 0x8CA9
#define GL_READ_FRAMEBUFFER_BINDING 0x8CAA
#define GL_FRAMEBUFFER_COMPLETE 0x8CD5
#define GL_COLOR_ATTACHMENT0 0x8CE0
#define GL_DEPTH_ATTACHMENT 0x8D00
#define GL_STENCIL_ATTACHMENT 0x8D20
#define GL_FRAMEBUFFER 0x8D40
#define GL_RENDERBUFFER 0x8D41

/* CGL, from OpenGL.framework (CGLTypes.h) */
typedef void *CGLContextObj, *CGLPixelFormatObj;
#define kCGLPFADoubleBuffer 5
#define kCGLPFAColorSize 8
#define kCGLPFAAlphaSize 11
#define kCGLPFADepthSize 12
#define kCGLPFAStencilSize 13
#define kCGLPFAAccelerated 73
#define kCGLPFAAllowOfflineRenderers 96
#define kCGLPFAOpenGLProfile 99
#define kCGLOGLPVersion_Legacy 0x1000
#define kCGLOGLPVersion_GL4_Core 0x4100

static int (*pCGLChoosePixelFormat)( const int *, CGLPixelFormatObj *, GLint * );
static int (*pCGLCreateContext)( CGLPixelFormatObj, CGLContextObj, CGLContextObj * );
static int (*pCGLDestroyContext)( CGLContextObj );
static int (*pCGLSetCurrentContext)( CGLContextObj );
static const char *(*pCGLErrorString)( int );

/* the framework's GL functions this file calls itself */
static const unsigned char *(*p_glGetString)( GLenum );
static GLenum (*p_glGetError)( void );
static void (*p_glGetIntegerv)( GLenum, GLint * );
static void (*p_glViewport)( GLint, GLint, GLsizei, GLsizei );
static void (*p_glScissor)( GLint, GLint, GLsizei, GLsizei );
static void (*p_glGenFramebuffers)( GLsizei, GLuint * );
static void (*p_glDeleteFramebuffers)( GLsizei, const GLuint * );
static void (*p_glBindFramebuffer)( GLenum, GLuint );
static void (*p_glFramebufferRenderbuffer)( GLenum, GLenum, GLenum, GLuint );
static GLenum (*p_glCheckFramebufferStatus)( GLenum );
static void (*p_glGenRenderbuffers)( GLsizei, GLuint * );
static void (*p_glBindRenderbuffer)( GLenum, GLuint );
static void (*p_glRenderbufferStorage)( GLenum, GLenum, GLsizei, GLsizei );
static void (*p_glDrawBuffer)( GLenum );
static void (*p_glReadBuffer)( GLenum );
static void (*p_glDrawBuffers)( GLsizei, const GLenum * );
static void (*p_glPixelStorei)( GLenum, GLint );
static void (*p_glBindBuffer)( GLenum, GLuint );
static void (*p_glReadPixels)( GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, void * );

#define LOG(...) do { fprintf( stderr, "winpad-egl: " __VA_ARGS__ ); fflush( stderr ); } while (0)

/* --------------------------------------------------------------- configs */

struct config
{
    EGLint red, green, blue, alpha, depth, stencil;
};

/* What a game of that time asks for first: 32-bit colour, 24-bit depth and an 8-bit stencil.
 * Every surface gets RGBA8 and packed depth 24 / stencil 8 whatever the config, so the others
 * only describe less. */
static const struct config configs[] =
{
    { 8, 8, 8, 8, 24, 8 },
    { 8, 8, 8, 0, 24, 8 },
    { 8, 8, 8, 8, 16, 0 },
    { 5, 6, 5, 0, 16, 0 },
};
#define CONFIG_COUNT ((EGLint)(sizeof(configs) / sizeof(configs[0])))

static const struct config *config_of( EGLConfig handle )
{
    intptr_t i = (intptr_t)handle - 1;
    return i >= 0 && i < CONFIG_COUNT ? &configs[i] : NULL;
}

/* ------------------------------------------------------ surfaces, contexts */

struct surface
{
    void *hwnd;              /* a window's, NULL for a pbuffer */
    EGLint width, height;
    GLuint color, depth;     /* renderbuffers, of share group GROUP */
    EGLint storage_width, storage_height;
    int group;
    unsigned char *pixels;   /* the last frame, BGRA, bottom-up */
    EGLint pixels_width, pixels_height;
    unsigned int swaps;
};

struct context
{
    CGLContextObj cgl;
    int group;               /* contexts that share objects have the same group */
    int core;                /* 4.1 core rather than 2.1 legacy */
    GLuint fbo;              /* this context's framebuffer for ... */
    struct surface *fbo_surface; /* ... this surface */
    GLuint app_draw, app_read;   /* the framebuffers the program bound, 0 = the surface's */
    int viewport_set;
};

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static __thread EGLint last_error = EGL_SUCCESS;
static __thread struct context *current;
static __thread struct surface *current_draw;
static __thread EGLenum bound_api = EGL_OPENGL_ES_API;
static int display_dummy;
static void *gl_lib;
static CGLPixelFormatObj pixel_format[2];  /* legacy, core */
static int next_group = 1;

/* The surfaces and contexts alive: a handle EGL did not hand out, or one already destroyed, is
 * an error (EGL_BAD_SURFACE / EGL_BAD_CONTEXT) as real EGL reports it, not a second free. */
static void *live[256];
static int live_count;

static void live_add( void *handle )
{
    pthread_mutex_lock( &lock );
    if (live_count < (int)(sizeof(live) / sizeof(live[0]))) live[live_count++] = handle;
    pthread_mutex_unlock( &lock );
}

static int live_remove( void *handle )
{
    int found = 0;
    pthread_mutex_lock( &lock );
    for (int i = 0; i < live_count; i++)
        if (live[i] == handle)
        {
            live[i] = live[--live_count];
            found = 1;
            break;
        }
    pthread_mutex_unlock( &lock );
    return found;
}

static EGLBoolean fail( EGLint error )
{
    last_error = error;
    return EGL_FALSE;
}

static EGLBoolean ok( void )
{
    last_error = EGL_SUCCESS;
    return EGL_TRUE;
}

static int load_gl( void )
{
    static int tried;
    if (tried++) return gl_lib != NULL;
    gl_lib = dlopen( "/System/Library/Frameworks/OpenGL.framework/OpenGL", RTLD_NOW | RTLD_LOCAL );
    if (!gl_lib)
    {
        LOG( "no OpenGL on this system (%s), no OpenGL\n", dlerror() );
        return 0;
    }
#define LOAD(f) if (!(f = dlsym( gl_lib, &(#f)[1] ))) { LOG( "OpenGL.framework has no %s, no OpenGL\n", &(#f)[1] ); gl_lib = NULL; return 0; }
    LOAD(pCGLChoosePixelFormat) LOAD(pCGLCreateContext) LOAD(pCGLDestroyContext) LOAD(pCGLSetCurrentContext)
    LOAD(pCGLErrorString)
#undef LOAD
#define LOAD(f) if (!(f = dlsym( gl_lib, &(#f)[2] ))) { LOG( "OpenGL.framework has no %s, no OpenGL\n", &(#f)[2] ); gl_lib = NULL; return 0; }
    LOAD(p_glGetString) LOAD(p_glGetError) LOAD(p_glGetIntegerv) LOAD(p_glViewport) LOAD(p_glScissor)
    LOAD(p_glGenFramebuffers) LOAD(p_glDeleteFramebuffers) LOAD(p_glBindFramebuffer) LOAD(p_glFramebufferRenderbuffer)
    LOAD(p_glCheckFramebufferStatus) LOAD(p_glGenRenderbuffers) LOAD(p_glBindRenderbuffer) LOAD(p_glRenderbufferStorage)
    LOAD(p_glDrawBuffer) LOAD(p_glReadBuffer) LOAD(p_glDrawBuffers) LOAD(p_glPixelStorei) LOAD(p_glBindBuffer)
    LOAD(p_glReadPixels)
#undef LOAD
    return 1;
}

static CGLPixelFormatObj get_pixel_format( int core )
{
    pthread_mutex_lock( &lock );
    if (!pixel_format[core])
    {
        const int attrs[] = { kCGLPFAOpenGLProfile, core ? kCGLOGLPVersion_GL4_Core : kCGLOGLPVersion_Legacy,
                              kCGLPFAAccelerated, kCGLPFAAllowOfflineRenderers, 0 };
        GLint n = 0;
        int err = pCGLChoosePixelFormat( attrs, &pixel_format[core], &n );
        if (err || !pixel_format[core]) LOG( "no %s pixel format: %s\n", core ? "4.1 core" : "legacy", pCGLErrorString( err ) );
    }
    pthread_mutex_unlock( &lock );
    return pixel_format[core];
}

/* ------------------------------------------------------------ the display */

static EGLDisplay egl_GetDisplay( void *native )
{
    return load_gl() ? &display_dummy : NULL;
}

static EGLDisplay egl_GetPlatformDisplay( EGLenum platform, void *native, const EGLAttrib *attribs )
{
    return egl_GetDisplay( native );
}

static EGLBoolean egl_Initialize( EGLDisplay dpy, EGLint *major, EGLint *minor )
{
    if (dpy != &display_dummy) return fail( EGL_BAD_DISPLAY );
    if (major) *major = 1;
    if (minor) *minor = 5;
    return ok();
}

static EGLBoolean egl_Terminate( EGLDisplay dpy )
{
    return ok();
}

static const char *egl_QueryString( EGLDisplay dpy, EGLint name )
{
    if (!dpy)
    {
        if (name == EGL_EXTENSIONS)
            return "EGL_EXT_platform_base EGL_KHR_client_get_all_proc_addresses EGL_MESA_platform_surfaceless";
        last_error = EGL_BAD_DISPLAY;
        return NULL;
    }
    switch (name)
    {
    case EGL_EXTENSIONS:
        return "EGL_KHR_create_context EGL_KHR_create_context_no_error EGL_KHR_no_config_context "
               "EGL_KHR_surfaceless_context";
    case EGL_VENDOR: return "WinPad";
    case EGL_VERSION: return "1.5 WinPad (OpenGL on macOS)";
    case EGL_CLIENT_APIS: return "OpenGL";
    }
    last_error = EGL_BAD_PARAMETER;
    return NULL;
}

static EGLint egl_GetError( void )
{
    EGLint e = last_error;
    last_error = EGL_SUCCESS;
    return e;
}

static EGLBoolean egl_GetConfigs( EGLDisplay dpy, EGLConfig *out, EGLint size, EGLint *count )
{
    EGLint i, n = 0;
    if (!count) return fail( EGL_BAD_PARAMETER );
    if (!out) *count = CONFIG_COUNT;
    else
    {
        for (i = 0; i < CONFIG_COUNT && n < size; i++) out[n++] = (EGLConfig)(intptr_t)(i + 1);
        *count = n;
    }
    return ok();
}

static EGLBoolean egl_ChooseConfig( EGLDisplay dpy, const EGLint *attribs, EGLConfig *out, EGLint size, EGLint *count )
{
    return egl_GetConfigs( dpy, out, size, count );
}

static EGLBoolean egl_GetConfigAttrib( EGLDisplay dpy, EGLConfig handle, EGLint attrib, EGLint *value )
{
    const struct config *c = config_of( handle );
    if (!c) return fail( EGL_BAD_CONFIG );
    switch (attrib)
    {
    case EGL_BUFFER_SIZE: *value = c->red + c->green + c->blue + c->alpha; break;
    case EGL_RED_SIZE: *value = c->red; break;
    case EGL_GREEN_SIZE: *value = c->green; break;
    case EGL_BLUE_SIZE: *value = c->blue; break;
    case EGL_ALPHA_SIZE: *value = c->alpha; break;
    case EGL_DEPTH_SIZE: *value = c->depth; break;
    case EGL_STENCIL_SIZE: *value = c->stencil; break;
    case EGL_CONFIG_ID: *value = (EGLint)(intptr_t)handle; break;
    case EGL_CONFIG_CAVEAT: *value = EGL_NONE; break;
    case EGL_LEVEL: *value = 0; break;
    case EGL_SAMPLES: case EGL_SAMPLE_BUFFERS: *value = 0; break;
    case EGL_SURFACE_TYPE: *value = EGL_WINDOW_BIT | EGL_PBUFFER_BIT; break;
    case EGL_RENDERABLE_TYPE: case EGL_CONFORMANT: *value = EGL_OPENGL_BIT; break;
    case EGL_COLOR_BUFFER_TYPE: *value = EGL_RGB_BUFFER; break;
    case EGL_NATIVE_RENDERABLE: *value = EGL_FALSE; break;
    case EGL_NATIVE_VISUAL_ID: case EGL_NATIVE_VISUAL_TYPE: *value = 0; break;
    case EGL_TRANSPARENT_TYPE: *value = EGL_NONE; break;
    case EGL_MAX_PBUFFER_WIDTH: case EGL_MAX_PBUFFER_HEIGHT: *value = 8192; break;
    case EGL_MAX_PBUFFER_PIXELS: *value = 8192 * 8192; break;
    case EGL_MIN_SWAP_INTERVAL: *value = 0; break;
    case EGL_MAX_SWAP_INTERVAL: *value = 1; break;
    default: return fail( EGL_BAD_ATTRIBUTE );
    }
    return ok();
}

/* --------------------------------------------------------------- surfaces */

static struct surface *new_surface( void *hwnd, EGLint width, EGLint height )
{
    struct surface *s = calloc( 1, sizeof(*s) );
    if (!s) return NULL;
    s->hwnd = hwnd;
    s->width = width > 0 ? width : 1;
    s->height = height > 0 ? height : 1;
    live_add( s );
    return s;
}

static EGLSurface egl_CreateWindowSurface( EGLDisplay dpy, EGLConfig config, void *hwnd, const EGLint *attribs )
{
    struct surface *s;
    if (!config_of( config )) { fail( EGL_BAD_CONFIG ); return NULL; }
    if (!(s = new_surface( hwnd, 1, 1 ))) { fail( EGL_BAD_ALLOC ); return NULL; }
    LOG( "window surface %p for hwnd %p\n", s, hwnd );
    ok();
    return s;
}

static EGLSurface egl_CreatePlatformWindowSurface( EGLDisplay dpy, EGLConfig config, void *native, const EGLAttrib *attribs )
{
    return egl_CreateWindowSurface( dpy, config, native, NULL );
}

static EGLSurface egl_CreatePbufferSurface( EGLDisplay dpy, EGLConfig config, const EGLint *attribs )
{
    EGLint width = 1, height = 1;
    struct surface *s;
    if (!config_of( config )) { fail( EGL_BAD_CONFIG ); return NULL; }
    for (; attribs && attribs[0] != EGL_NONE; attribs += 2)
    {
        if (attribs[0] == EGL_WIDTH) width = attribs[1];
        else if (attribs[0] == EGL_HEIGHT) height = attribs[1];
    }
    if (!(s = new_surface( NULL, width, height ))) { fail( EGL_BAD_ALLOC ); return NULL; }
    LOG( "pbuffer surface %p %dx%d\n", s, width, height );
    ok();
    return s;
}

static EGLBoolean egl_DestroySurface( EGLDisplay dpy, EGLSurface handle )
{
    struct surface *s = handle;
    if (!s || !live_remove( s ))
    {
        LOG( "eglDestroySurface of %p, which is not a live surface\n", s );
        return fail( EGL_BAD_SURFACE );
    }
    LOG( "surface %p destroyed after %u swaps\n", s, s->swaps );
    /* its renderbuffers go with their share group; a surface lives as long as its window */
    if (current_draw == s) current_draw = NULL;
    if (current && current->fbo_surface == s) current->fbo_surface = NULL;
    free( s->pixels );
    free( s );
    return ok();
}

static EGLBoolean egl_QuerySurface( EGLDisplay dpy, EGLSurface handle, EGLint attrib, EGLint *value )
{
    struct surface *s = handle;
    if (!s) return fail( EGL_BAD_SURFACE );
    switch (attrib)
    {
    case EGL_WIDTH: *value = s->width; break;
    case EGL_HEIGHT: *value = s->height; break;
    case EGL_RENDER_BUFFER: *value = EGL_BACK_BUFFER; break;
    default: return fail( EGL_BAD_ATTRIBUTE );
    }
    return ok();
}

static EGLBoolean egl_SurfaceAttrib( EGLDisplay dpy, EGLSurface s, EGLint attrib, EGLint value )
{
    return ok();
}

/* The framebuffer the GL binds for what the program calls FBO (0: the surface's). */
static GLuint real_fbo( struct context *ctx, GLuint fbo )
{
    if (fbo) return fbo;
    return ctx->fbo_surface ? ctx->fbo : 0;
}

/* Binds what the program has bound, with the surface's framebuffer for its 0. */
static void rebind( struct context *ctx )
{
    p_glBindFramebuffer( GL_DRAW_FRAMEBUFFER, real_fbo( ctx, ctx->app_draw ) );
    p_glBindFramebuffer( GL_READ_FRAMEBUFFER, real_fbo( ctx, ctx->app_read ) );
}

/* Gives the current context's framebuffer for S storage of S's size and binds it where the
 * program has framebuffer 0 bound. The context is current. */
static void bind_surface( struct context *ctx, struct surface *s )
{
    GLint rb = 0;

    if (!s)
    {
        ctx->fbo_surface = NULL;
        rebind( ctx );
        return;
    }
    if (s->group != ctx->group)
    {
        /* drawn by contexts that share nothing: this one gets storage of its own */
        if (s->group) LOG( "surface %p moves to another share group, its contents are lost\n", s );
        s->color = s->depth = 0;
        s->storage_width = s->storage_height = 0;
        s->group = ctx->group;
    }
    if (s->storage_width != s->width || s->storage_height != s->height)
    {
        p_glGetIntegerv( GL_RENDERBUFFER_BINDING, &rb );
        if (!s->color) p_glGenRenderbuffers( 1, &s->color );
        if (!s->depth) p_glGenRenderbuffers( 1, &s->depth );
        p_glBindRenderbuffer( GL_RENDERBUFFER, s->color );
        p_glRenderbufferStorage( GL_RENDERBUFFER, GL_RGBA8, s->width, s->height );
        p_glBindRenderbuffer( GL_RENDERBUFFER, s->depth );
        p_glRenderbufferStorage( GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, s->width, s->height );
        p_glBindRenderbuffer( GL_RENDERBUFFER, rb );
        s->storage_width = s->width;
        s->storage_height = s->height;
        ctx->fbo_surface = NULL;  /* attach again */
    }
    if (ctx->fbo_surface != s)
    {
        GLenum status;
        if (!ctx->fbo) p_glGenFramebuffers( 1, &ctx->fbo );
        p_glBindFramebuffer( GL_FRAMEBUFFER, ctx->fbo );
        p_glFramebufferRenderbuffer( GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, s->color );
        p_glFramebufferRenderbuffer( GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, s->depth );
        p_glFramebufferRenderbuffer( GL_FRAMEBUFFER, GL_STENCIL_ATTACHMENT, GL_RENDERBUFFER, s->depth );
        status = p_glCheckFramebufferStatus( GL_FRAMEBUFFER );
        if (status != GL_FRAMEBUFFER_COMPLETE)
            LOG( "framebuffer %u for surface %p (%dx%d) is not complete: %#x\n", ctx->fbo, s, s->width, s->height, status );
        ctx->fbo_surface = s;
    }
    rebind( ctx );
}

/* win32u: the window's client area is now WIDTH x HEIGHT. */
static void winpad_SurfaceResize( EGLSurface handle, int width, int height )
{
    struct surface *s = handle;
    if (!s || (s->width == width && s->height == height)) return;
    LOG( "surface %p is now %dx%d\n", s, width, height );
    s->width = width > 0 ? width : 1;
    s->height = height > 0 ? height : 1;
    if (current && current_draw == s) bind_surface( current, s );
}

/* win32u: the last frame eglSwapBuffers read, BGRA rows bottom up. */
static const void *winpad_SurfacePixels( EGLSurface handle, int *width, int *height )
{
    struct surface *s = handle;
    if (!s || !s->pixels) return NULL;
    *width = s->pixels_width;
    *height = s->pixels_height;
    return s->pixels;
}

/* -------------------------------------------------- the program's framebuffer 0 */

/* A window's buffer (GL_BACK...) as the surface's colour attachment while framebuffer 0 is
 * bound; GL_NONE and an FBO's attachments stay. */
static GLenum map_buffer( GLuint app_fbo, GLenum buf )
{
    if (!current || !current->fbo_surface || app_fbo) return buf;
    switch (buf)
    {
    case GL_FRONT_LEFT: case GL_FRONT_RIGHT: case GL_BACK_LEFT: case GL_BACK_RIGHT:
    case GL_FRONT: case GL_BACK: case GL_LEFT: case GL_RIGHT: case GL_FRONT_AND_BACK:
        return GL_COLOR_ATTACHMENT0;
    }
    return buf;
}

/* GL_EXTENSIONS of a legacy (2.1) context: games of the Quake III era copy the string into a
 * fixed buffer (Medal of Honor: Allied Assault overflowed its own with macOS's 3 KB list and
 * crashed, as on a modern PC without the driver's extension limit). Only the extensions of
 * that time (up to about 2004) that macOS has, in macOS's order: well under 1 KB.
 * WINPAD_GL_ALL_EXTENSIONS=1 gives the whole list. A core context keeps it (glGetStringi). */
static const char *const old_extensions[] =
{
    "GL_ARB_multitexture", "GL_ARB_texture_env_add", "GL_ARB_texture_env_combine", "GL_ARB_texture_env_dot3",
    "GL_ARB_texture_env_crossbar", "GL_ARB_texture_compression", "GL_ARB_texture_cube_map",
    "GL_ARB_texture_border_clamp", "GL_ARB_texture_mirrored_repeat", "GL_ARB_transpose_matrix",
    "GL_ARB_multisample", "GL_ARB_point_parameters", "GL_ARB_depth_texture", "GL_ARB_shadow", "GL_ARB_window_pos",
    "GL_ARB_vertex_program", "GL_ARB_fragment_program", "GL_ARB_vertex_buffer_object", "GL_ARB_occlusion_query",
    "GL_ARB_shader_objects", "GL_ARB_vertex_shader", "GL_ARB_fragment_shader", "GL_ARB_shading_language_100",
    "GL_ARB_texture_non_power_of_two", "GL_ARB_point_sprite", "GL_ARB_draw_buffers", "GL_ARB_texture_rectangle",
    "GL_EXT_abgr", "GL_EXT_bgra", "GL_EXT_blend_color", "GL_EXT_blend_func_separate", "GL_EXT_blend_minmax",
    "GL_EXT_blend_subtract", "GL_EXT_draw_range_elements", "GL_EXT_fog_coord", "GL_EXT_multi_draw_arrays",
    "GL_EXT_rescale_normal", "GL_EXT_secondary_color", "GL_EXT_separate_specular_color", "GL_EXT_shadow_funcs",
    "GL_EXT_stencil_two_side", "GL_EXT_stencil_wrap", "GL_EXT_texture_compression_s3tc", "GL_EXT_texture_env_add",
    "GL_EXT_texture_filter_anisotropic", "GL_EXT_texture_lod_bias", "GL_EXT_texture_rectangle",
    "GL_ATI_texture_env_combine3", "GL_NV_blend_square", "GL_NV_fog_distance", "GL_NV_texgen_reflection",
    "GL_SGIS_generate_mipmap", "GL_SGIS_texture_edge_clamp", "GL_SGIS_texture_lod", "GL_IBM_rasterpos_clip",
};

static const unsigned char *wrap_glGetString( GLenum name )
{
    static char *legacy;
    const unsigned char *s = p_glGetString( name );
    const char *all = getenv( "WINPAD_GL_ALL_EXTENSIONS" );

    if (name != 0x1F03 /* GL_EXTENSIONS */ || !s || !current || current->core || (all && *all == '1')) return s;
    pthread_mutex_lock( &lock );
    if (!legacy && (legacy = calloc( 1, strlen( (const char *)s ) + 1 )))
    {
        const char *p = (const char *)s;
        while (*p)
        {
            size_t len = strcspn( p, " " );
            for (size_t i = 0; len && i < sizeof(old_extensions) / sizeof(old_extensions[0]); i++)
                if (strlen( old_extensions[i] ) == len && !strncmp( p, old_extensions[i], len ))
                {
                    if (*legacy) strcat( legacy, " " );
                    strncat( legacy, p, len );
                    break;
                }
            p += len;
            while (*p == ' ') p++;
        }
        LOG( "GL_EXTENSIONS for a 2.1 context: %zu of %zu characters, the extensions of games up to about 2004\n",
             strlen( legacy ), strlen( (const char *)s ) );
    }
    pthread_mutex_unlock( &lock );
    return legacy ? (const unsigned char *)legacy : s;
}

static void wrap_glBindFramebuffer( GLenum target, GLuint fbo )
{
    if (!current) { p_glBindFramebuffer( target, fbo ); return; }
    if (target == GL_FRAMEBUFFER || target == GL_DRAW_FRAMEBUFFER) current->app_draw = fbo;
    if (target == GL_FRAMEBUFFER || target == GL_READ_FRAMEBUFFER) current->app_read = fbo;
    p_glBindFramebuffer( target, real_fbo( current, fbo ) );
}

static void wrap_glDeleteFramebuffers( GLsizei n, const GLuint *fbos )
{
    p_glDeleteFramebuffers( n, fbos );
    if (!current || !fbos) return;
    for (GLsizei i = 0; i < n; i++)
    {
        /* deleting the bound one binds 0, which is the surface's */
        if (fbos[i] && fbos[i] == current->app_draw) current->app_draw = 0;
        if (fbos[i] && fbos[i] == current->app_read) current->app_read = 0;
    }
    rebind( current );
}

static void wrap_glDrawBuffer( GLenum buf )
{
    p_glDrawBuffer( current ? map_buffer( current->app_draw, buf ) : buf );
}

static void wrap_glReadBuffer( GLenum buf )
{
    p_glReadBuffer( current ? map_buffer( current->app_read, buf ) : buf );
}

static void wrap_glDrawBuffers( GLsizei n, const GLenum *bufs )
{
    GLenum mapped[16];
    if (!current || !bufs || n <= 0 || n > 16) { p_glDrawBuffers( n, bufs ); return; }
    for (GLsizei i = 0; i < n; i++) mapped[i] = map_buffer( current->app_draw, bufs[i] );
    p_glDrawBuffers( n, mapped );
}

static void wrap_glGetIntegerv( GLenum pname, GLint *data )
{
    p_glGetIntegerv( pname, data );
    if (!current || !data) return;
    switch (pname)
    {
    case GL_DRAW_FRAMEBUFFER_BINDING:
        *data = current->app_draw;
        break;
    case GL_READ_FRAMEBUFFER_BINDING:
        *data = current->app_read;
        break;
    case GL_DRAW_BUFFER: case GL_DRAW_BUFFER0:
        if (current->fbo_surface && !current->app_draw && *data == GL_COLOR_ATTACHMENT0) *data = GL_BACK;
        break;
    case GL_READ_BUFFER:
        if (current->fbo_surface && !current->app_read && *data == GL_COLOR_ATTACHMENT0) *data = GL_BACK;
        break;
    case GL_DOUBLEBUFFER:
        if (current->fbo_surface) *data = 1;
        break;
    }
}

static const struct { const char *name; void *func; } gl_wrappers[] =
{
    { "glBindFramebuffer", (void *)wrap_glBindFramebuffer },
    { "glBindFramebufferEXT", (void *)wrap_glBindFramebuffer },
    { "glDeleteFramebuffers", (void *)wrap_glDeleteFramebuffers },
    { "glDeleteFramebuffersEXT", (void *)wrap_glDeleteFramebuffers },
    { "glDrawBuffer", (void *)wrap_glDrawBuffer },
    { "glReadBuffer", (void *)wrap_glReadBuffer },
    { "glDrawBuffers", (void *)wrap_glDrawBuffers },
    { "glDrawBuffersARB", (void *)wrap_glDrawBuffers },
    { "glGetIntegerv", (void *)wrap_glGetIntegerv },
    { "glGetString", (void *)wrap_glGetString },
};

/* --------------------------------------------------------------- contexts */

static EGLBoolean egl_BindAPI( EGLenum api )
{
    if (api != EGL_OPENGL_API && api != EGL_OPENGL_ES_API) return fail( EGL_BAD_PARAMETER );
    bound_api = api;
    return ok();
}

static EGLenum egl_QueryAPI( void )
{
    return bound_api;
}

static EGLContext egl_CreateContext( EGLDisplay dpy, EGLConfig config, EGLContext share_handle, const EGLint *attribs )
{
    struct context *share = share_handle, *ctx;
    EGLint major = 1, minor = 0, profile = 0;
    CGLPixelFormatObj pf;
    CGLContextObj cgl = NULL;
    int core, err;
    static int logged;

    if (!load_gl()) { fail( EGL_BAD_DISPLAY ); return NULL; }
    if (bound_api != EGL_OPENGL_API) { fail( EGL_BAD_MATCH ); return NULL; }
    for (; attribs && attribs[0] != EGL_NONE; attribs += 2)
    {
        switch (attribs[0])
        {
        case EGL_CONTEXT_MAJOR_VERSION: major = attribs[1]; break;
        case EGL_CONTEXT_MINOR_VERSION: minor = attribs[1]; break;
        case EGL_CONTEXT_OPENGL_PROFILE_MASK: profile = attribs[1]; break;
        case EGL_CONTEXT_FLAGS: case EGL_CONTEXT_OPENGL_NO_ERROR: break;
        default: LOG( "context attribute %#x = %#x ignored\n", attribs[0], attribs[1] ); break;
        }
    }
    /* macOS has 2.1 with the compatibility features, and 3.2 to 4.1 core only */
    core = major >= 3 && (profile & EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT);
    if ((!core && (major > 2 || (major == 2 && minor > 1))) || major > 4 || (major == 4 && minor > 1) ||
        (major == 3 && minor < 2 && core))
    {
        LOG( "OpenGL %d.%d%s asked for: macOS has 2.1, or 3.2 to 4.1 core\n", major, minor,
             (profile & EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT) ? " core" : "" );
        fail( EGL_BAD_MATCH );
        return NULL;
    }
    if (share && share->core != core)
    {
        LOG( "a %s context cannot share with a %s one\n", core ? "core" : "legacy", share->core ? "core" : "legacy" );
        fail( EGL_BAD_MATCH );
        return NULL;
    }
    if (!(pf = get_pixel_format( core ))) { fail( EGL_BAD_ALLOC ); return NULL; }
    if ((err = pCGLCreateContext( pf, share ? share->cgl : NULL, &cgl )) || !cgl)
    {
        LOG( "no OpenGL context: %s\n", pCGLErrorString( err ) );
        fail( EGL_BAD_ALLOC );
        return NULL;
    }
    if (!(ctx = calloc( 1, sizeof(*ctx) ))) { pCGLDestroyContext( cgl ); fail( EGL_BAD_ALLOC ); return NULL; }
    ctx->cgl = cgl;
    ctx->core = core;
    pthread_mutex_lock( &lock );
    ctx->group = share ? share->group : next_group++;
    pthread_mutex_unlock( &lock );
    live_add( ctx );
    if (!logged++)
    {
        pCGLSetCurrentContext( cgl );
        LOG( "OpenGL on macOS: %s, %s\n", (const char *)p_glGetString( GL_RENDERER ), (const char *)p_glGetString( GL_VERSION ) );
        pCGLSetCurrentContext( current ? current->cgl : NULL );
    }
    LOG( "context %p (OpenGL %d.%d%s asked for, shares with %p)\n", ctx, major, minor, core ? " core" : "", share );
    ok();
    return ctx;
}

static EGLBoolean egl_DestroyContext( EGLDisplay dpy, EGLContext handle )
{
    struct context *ctx = handle;
    if (!ctx || !live_remove( ctx ))
    {
        LOG( "eglDestroyContext of %p, which is not a live context\n", ctx );
        return fail( EGL_BAD_CONTEXT );
    }
    LOG( "context %p destroyed\n", ctx );
    if (current == ctx)
    {
        pCGLSetCurrentContext( NULL );
        current = NULL;
        current_draw = NULL;
    }
    pCGLDestroyContext( ctx->cgl );
    free( ctx );
    return ok();
}

static EGLBoolean egl_MakeCurrent( EGLDisplay dpy, EGLSurface draw, EGLSurface read, EGLContext handle )
{
    struct context *ctx = handle;
    struct surface *s = draw;

    if (!ctx)
    {
        if (gl_lib) pCGLSetCurrentContext( NULL );
        current = NULL;
        current_draw = NULL;
        return ok();
    }
    if (pCGLSetCurrentContext( ctx->cgl )) return fail( EGL_BAD_CONTEXT );
    current = ctx;
    current_draw = s;
    bind_surface( ctx, s );
    if (s && !ctx->viewport_set)
    {
        /* as on a real drawable: viewport and scissor box cover it on the first MakeCurrent */
        p_glViewport( 0, 0, s->width, s->height );
        p_glScissor( 0, 0, s->width, s->height );
        ctx->viewport_set = 1;
    }
    if (read && read != draw) LOG( "a read surface apart from the draw surface is not supported\n" );
    return ok();
}

static EGLContext egl_GetCurrentContext( void )
{
    return current;
}

static EGLSurface egl_GetCurrentSurface( EGLint which )
{
    return current_draw;
}

static EGLDisplay egl_GetCurrentDisplay( void )
{
    return current ? &display_dummy : NULL;
}

static EGLBoolean egl_QueryContext( EGLDisplay dpy, EGLContext ctx, EGLint attrib, EGLint *value )
{
    return fail( EGL_BAD_ATTRIBUTE );
}

static EGLBoolean egl_SwapBuffers( EGLDisplay dpy, EGLSurface handle )
{
    struct surface *s = handle;
    GLint read_fbo = 0, pack_buffer = 0, align = 4, row = 0, skip_rows = 0, skip_pixels = 0;
    size_t size, i;

    if (!s) return fail( EGL_BAD_SURFACE );
    if (!current || current_draw != s || current->fbo_surface != s) return ok();  /* nothing drawn here */
    size = (size_t)s->width * s->height * 4;
    if (s->pixels_width != s->width || s->pixels_height != s->height)
    {
        free( s->pixels );
        if (!(s->pixels = malloc( size ))) { s->pixels_width = s->pixels_height = 0; return fail( EGL_BAD_ALLOC ); }
        s->pixels_width = s->width;
        s->pixels_height = s->height;
    }
    p_glGetIntegerv( GL_READ_FRAMEBUFFER_BINDING, &read_fbo );
    p_glGetIntegerv( GL_PIXEL_PACK_BUFFER_BINDING, &pack_buffer );
    p_glGetIntegerv( GL_PACK_ALIGNMENT, &align );
    p_glGetIntegerv( GL_PACK_ROW_LENGTH, &row );
    p_glGetIntegerv( GL_PACK_SKIP_ROWS, &skip_rows );
    p_glGetIntegerv( GL_PACK_SKIP_PIXELS, &skip_pixels );
    p_glBindFramebuffer( GL_READ_FRAMEBUFFER, current->fbo );
    p_glReadBuffer( GL_COLOR_ATTACHMENT0 );
    if (pack_buffer) p_glBindBuffer( GL_PIXEL_PACK_BUFFER, 0 );
    p_glPixelStorei( GL_PACK_ALIGNMENT, 4 );
    p_glPixelStorei( GL_PACK_ROW_LENGTH, 0 );
    p_glPixelStorei( GL_PACK_SKIP_ROWS, 0 );
    p_glPixelStorei( GL_PACK_SKIP_PIXELS, 0 );
    p_glReadPixels( 0, 0, s->width, s->height, GL_BGRA, GL_UNSIGNED_INT_8_8_8_8_REV, s->pixels );
    p_glPixelStorei( GL_PACK_ALIGNMENT, align );
    p_glPixelStorei( GL_PACK_ROW_LENGTH, row );
    p_glPixelStorei( GL_PACK_SKIP_ROWS, skip_rows );
    p_glPixelStorei( GL_PACK_SKIP_PIXELS, skip_pixels );
    if (pack_buffer) p_glBindBuffer( GL_PIXEL_PACK_BUFFER, pack_buffer );
    p_glBindFramebuffer( GL_READ_FRAMEBUFFER, read_fbo );
    for (i = 3; i < size; i += 4) s->pixels[i] = 0xff;
    if (++s->swaps <= 3 || !(s->swaps % 600))
    {
        const unsigned char *c = s->pixels + ((size_t)(s->height / 2) * s->width + s->width / 2) * 4;
        LOG( "swap %u of surface %p, %dx%d, centre pixel BGR %02x%02x%02x\n", s->swaps, s, s->width, s->height,
             c[0], c[1], c[2] );
    }
    return ok();
}

static EGLBoolean egl_SwapInterval( EGLDisplay dpy, EGLint interval )
{
    return ok();
}

static EGLBoolean egl_ReleaseThread( void )
{
    return egl_MakeCurrent( &display_dummy, NULL, NULL, NULL );
}

static EGLBoolean egl_WaitClient( void ) { return ok(); }
static EGLBoolean egl_WaitGL( void ) { return ok(); }
static EGLBoolean egl_WaitNative( EGLint engine ) { return ok(); }

/* Everything else win32u looks up: fails as unsupported. */
static EGLBoolean egl_unsupported( void )
{
    return fail( EGL_BAD_MATCH );
}

/* ----------------------------------------------------------------- lookup */

static const struct { const char *name; void *func; } egl_funcs[] =
{
#define F(n) { "egl" #n, (void *)egl_##n }
    F(BindAPI), F(ChooseConfig), F(CreateContext), F(CreatePbufferSurface), F(CreatePlatformWindowSurface),
    F(CreateWindowSurface), F(DestroyContext), F(DestroySurface), F(GetConfigAttrib), F(GetConfigs),
    F(GetCurrentContext), F(GetCurrentDisplay), F(GetCurrentSurface), F(GetDisplay), F(GetError),
    F(GetPlatformDisplay), F(Initialize), F(MakeCurrent), F(QueryAPI), F(QueryContext), F(QueryString),
    F(QuerySurface), F(ReleaseThread), F(SurfaceAttrib), F(SwapBuffers), F(SwapInterval), F(Terminate),
    F(WaitClient), F(WaitGL), F(WaitNative),
#undef F
    { "winpadEGLSurfacePixels", (void *)winpad_SurfacePixels },
    { "winpadEGLSurfaceResize", (void *)winpad_SurfaceResize },
};

static void *egl_GetProcAddress( const char *name );

__attribute__((visibility("default"))) void *winpad_egl_get_proc_address( const char *name )
{
    return egl_GetProcAddress( name );
}

static void *egl_GetProcAddress( const char *name )
{
    size_t i;
    if (!name) return NULL;
    if (!strcmp( name, "eglGetProcAddress" )) return (void *)egl_GetProcAddress;
    for (i = 0; i < sizeof(egl_funcs) / sizeof(egl_funcs[0]); i++)
        if (!strcmp( name, egl_funcs[i].name )) return egl_funcs[i].func;
    if (!strncmp( name, "egl", 3 )) return (void *)egl_unsupported;
    if (!load_gl()) return NULL;
    for (i = 0; i < sizeof(gl_wrappers) / sizeof(gl_wrappers[0]); i++)
        if (!strcmp( name, gl_wrappers[i].name )) return gl_wrappers[i].func;
    return dlsym( gl_lib, name );
}
