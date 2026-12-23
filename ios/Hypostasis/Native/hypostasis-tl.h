/* Mac apps without macOS (experimental): the translation layer (../../../tl) as the Swift side sees it. */
#ifndef HYPOSTASIS_TL_H
#define HYPOSTASIS_TL_H

#include <stddef.h>
#include <stdint.h>

/* Copies what a .dmg holds at its top level into dir: every .app folder, and every lone Mach-O program. Returns how
   many it copied (0 if the image holds neither), or -1 with a reason in err. */
int hypostasis_tl_import_dmg(const char *dmg, const char *dir, char *err, size_t errlen);

/* What an app or program is. kind: what its code needs, worst first (an app linking AppKit is HYPOSTASIS_TL_APPKIT even
   if it also links Foundation). 0, or -1 with a reason in err. */
enum HypostasisTlKind {
    HYPOSTASIS_TL_PROGRAM,   /* a command-line program: libSystem, Foundation, Swift and the like, all on iOS */
    HYPOSTASIS_TL_SWIFTUI,   /* a SwiftUI app without AppKit's own calls */
    HYPOSTASIS_TL_CATALYST,  /* a Mac Catalyst app (UIKit) */
    HYPOSTASIS_TL_APPKIT,    /* an AppKit app: needs an AppKit, which iOS lacks */
    HYPOSTASIS_TL_INTEL,     /* no arm64 code at all */
};
typedef struct HypostasisTlInfo {
    char name[256], identifier[256], min_macos[32];
    char executable[1024]; /* the Mach-O to run */
    int arm64, x86_64, kind;
    int libraries;         /* how many libraries it links */
} HypostasisTlInfo;
int hypostasis_tl_info(const char *path, HypostasisTlInfo *info, char *err, size_t errlen);

/* Runs a program's main on a thread of its own, in this process, through Hypostasis's own loader, its standard output
   and error going to the file out_path. Needs JIT on, and no Mac started in this launch (the loader takes the far
   end of the JIT region and remaps part of it). Returns main's result (or the code it passed to exit), or -1 with a
   reason in err if it could not be loaded. Blocks until it returns. */
int hypostasis_tl_run(const char *path, const char *out_path, char *err, size_t errlen);
/* A Mac app ran in this launch: no Mac can start, and no other program run, until Hypostasis is opened again. */
int hypostasis_tl_used(void);
int hypostasis_tl_ran_program(void);

/* ---- Mac apps with windows (experimental; hypostasis-tl-app.m): an AppKit app runs on the main thread against Hypostasis's
   AppKit, one per launch, and no Mac can start after it. ---- */
/* The screen the app sees, in points, and its scale. Before hypostasis_tl_app_load. */
void hypostasis_tl_app_set_screen(double width, double height, double scale);
/* Called on the main thread whenever a window appears, goes, or changes. */
void hypostasis_tl_app_on_change(void (*callback)(void));
/* Loads the app (any thread; it takes a while for a big one). 0, or -1 with a reason in err. */
int hypostasis_tl_app_load(const char *app_path, char *err, size_t errlen);
/* Runs the app's main on the calling thread, which must be the main thread; returns when the app quits. */
int hypostasis_tl_app_run(void);
/* The same, entered from a run-loop timer on the main thread shortly (see hypostasis-tl-app.m); finished gets main's result. */
void hypostasis_tl_app_run_soon(void (*finished)(int));
/* The app's windows on screen, back to front: count, the layer to show (a CALayer *), and the frame in screen points
   (origin at the bottom left, as the app sees it). */
int hypostasis_tl_app_window_count(void);
void *hypostasis_tl_app_window_layer(int index);
int hypostasis_tl_app_window_frame(int index, double *x, double *y, double *w, double *h);
double hypostasis_tl_app_screen_height(void);
/* Input in screen points, origin at the bottom left. type is AppKit's NSEventType (1 left down, 2 left up, 5 moved,
   6 left dragged, 3/4 right down/up); phase is NSEventPhase; flags AppKit's modifier flags. */
void hypostasis_tl_app_mouse(int type, double x, double y, int clicks, unsigned long flags);
void hypostasis_tl_app_scroll(double x, double y, double dx, double dy, int phase);
void hypostasis_tl_app_key(int down, unsigned short keycode, const char *chars, unsigned long flags);

#endif
