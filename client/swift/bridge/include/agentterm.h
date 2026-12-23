// The Rust core, for the apps in Swift. Every function may be called on any thread, but the screen
// is only for one at a time. Texts are UTF-8. A text that is returned is freed with at_text_free.
#ifndef AGENTTERM_H
#define AGENTTERM_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct ATApp ATApp;
typedef struct ATScreen ATScreen;

typedef enum : int32_t { ATDeviceMac = 0, ATDeviceIphone = 1, ATDeviceIpad = 2 } ATDevice;

/// What has to be shown again: at_state, or at_draw.
typedef enum : int32_t { ATChangeState = 0, ATChangeScreen = 1 } ATChange;

/// Called on any thread. It must not call back into the core: go over to the main thread first.
typedef void (*ATChanged)(void *context, ATChange change);

typedef enum : int32_t { ATShift = 1, ATControl = 2, ATAlt = 4 } ATModifiers;

typedef enum : int32_t {
    ATKeyEscape = 0,
    ATKeyTab,
    ATKeyEnter,
    ATKeyBackspace,
    ATKeyDelete,
    ATKeyUp,
    ATKeyDown,
    ATKeyLeft,
    ATKeyRight,
    ATKeyHome,
    ATKeyEnd,
    ATKeyPageUp,
    ATKeyPageDown,
    ATKeyInsert,
    ATKeyF1,  // F2 to F12 follow
    ATKeyF12 = ATKeyF1 + 11,
} ATKey;

typedef enum : int32_t { ATMousePress = 0, ATMouseRelease = 1, ATMouseMove = 2 } ATMouse;
typedef enum : int32_t { ATButtonNone = 0, ATButtonLeft = 1, ATButtonRight = 2, ATButtonMiddle = 3 } ATButton;

/// From the first cell's corner, in the unit of the cells' size.
typedef struct {
    double x, y, cell_width, cell_height;
} ATPlace;

enum {
    ATBold = 1 << 0,
    ATItalic = 1 << 1,
    ATFaint = 1 << 2,
    ATInverse = 1 << 4,
    ATInvisible = 1 << 5,
    ATStrikethrough = 1 << 6,
    ATUnderline = 7 << 8,  // which kind: 0 is none
    ATWide = 1 << 16,      // two cells; the next one is empty
    ATSelected = 1 << 17,
};

typedef struct {
    uint32_t codepoint;   // 0 for a blank
    uint32_t foreground;  // 0xFFRRGGBB, or 0 for the window's own
    uint32_t background;
    uint32_t flags;
} ATCell;

typedef struct {
    const ATCell *cells;  // rows after each other; good until the next at_draw
    size_t count;
    uint16_t cols;
    bool has_cursor;
    uint16_t cursor_x, cursor_y;
    uint8_t cursor_style;  // bar 0, block 1, underline 2, hollow 3
    // Where what is in view lies among all lines.
    uint64_t lines, lines_above, lines_in_view;
} ATScreenInfo;

/// Where this build keeps what it has to. A development build has a folder of its own.
char *at_folder(void);
/// Starts the computer's own host, `agenttermd` beside the app, when none runs. It goes on when the
/// app ends. NULL when it answers, else why it does not. It blocks until then.
char *at_start_host(void);

/// Starts the core. It is there until the program ends, and so must `context` be. `folder` holds
/// what it keeps. With `has_host` the computer's own host is among the computers, with the id "here",
/// and is started when it is connected to.
ATApp *at_start(const char *folder, const char *device, ATDevice kind, bool has_host, void *context,
                ATChanged changed);

/// Everything the app shows but the terminal, as JSON.
char *at_state(const ATApp *app);
/// The link that pairs another device, while one is asked for with "startPairing"; or NULL.
char *at_pairing_link(const ATApp *app);
/// Until when it is good, in seconds since 1970; 0 without one.
double at_pairing_ends(const ATApp *app);
/// What the user did: the names are in core/model/src/acts.rs. False for one that is not there.
bool at_act(const ATApp *app, const char *name, const char *value);

/// Starts a session: a shell without a command. Each may be NULL.
void at_create(const ATApp *app, const char *command, const char *title, const char *folder);
void at_open(const ATApp *app, uint32_t session);
void at_end(const ATApp *app, uint32_t session);

void at_resize(const ATApp *app, uint32_t cols, uint32_t rows);
void at_type(const ATApp *app, const char *text, int32_t modifiers);
void at_key(const ATApp *app, ATKey key, int32_t modifiers);
/// `at` is in milliseconds, of a clock that only goes forward.
void at_mouse(const ATApp *app, ATMouse action, ATButton button, ATPlace place, int32_t modifiers, uint64_t at);
/// Up for a negative number of lines.
void at_wheel(const ATApp *app, int32_t lines, ATPlace place, int32_t modifiers);
bool at_wants_mouse(const ATApp *app);
char *at_link_at(const ATApp *app, ATPlace place);
char *at_selected_text(const ATApp *app);

/// NULL when there is no memory for one.
ATScreen *at_screen_new(void);
void at_screen_free(ATScreen *screen);
/// Reads what is in view. False when nothing changed since it last did.
bool at_draw(const ATApp *app, ATScreen *screen);
ATScreenInfo at_screen_info(const ATScreen *screen);
/// All of a character of several code points, of which its cell holds the first; else NULL.
char *at_screen_cluster(const ATScreen *screen, uint32_t cell);

void at_text_free(char *text);

#endif
