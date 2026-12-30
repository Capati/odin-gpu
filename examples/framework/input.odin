package application

Input_Action :: enum {
    None,
    Pressed,
    Released,
}

Quit_Event :: struct {}

Resize_Event :: struct {
    width, height: u32,
}

Key_Event :: struct {
    key:      Key,
    scancode: Scancode,
    action:   Input_Action,
    ctrl:     bool,
    shift:    bool,
    alt:      bool,
}

Mouse_Button_Event :: struct {
    button: Mouse_Button,
    pos:    [2]f32,
    action: Input_Action,
}

Mouse_Motion_Event :: struct {
    pos: [2]f32,
}

Touch_Phase :: enum {
    Down,
    Move,
    Up,
    Cancel,
}

// Raw touch pointer event. `id` identifies one finger for its lifetime, so
// consumers can recognize single-finger drags and two-finger gestures. Positions
// use the same framebuffer-pixel coordinates as mouse events. Native builds have
// no touch producer yet; the web backend emits these from pointer events.
Touch_Event :: struct {
    id:    int,
    phase: Touch_Phase,
    pos:   [2]f32,
}

// Scroll delta in wheel notches: 1.0 is one wheel notch, fractional on
// precision touchpads. Native GLFW reports notches directly; the web backend
// normalizes DOM pixel/line/page deltas to the same unit.
Mouse_Wheel_Event :: [2]f32

Char_Event :: struct {
    bytes: [4]u8,
    size:  int,
}

Minimized_Event :: struct {
    minimized: bool,
}

Restored_Event :: struct {
    restored: bool,
}

Event :: union {
    Quit_Event,
    Resize_Event,
    Key_Event,
    Char_Event,
    Mouse_Button_Event,
    Mouse_Wheel_Event,
    Mouse_Motion_Event,
    Touch_Event,
    Minimized_Event,
    Restored_Event,
}

dispatch_event :: #force_inline proc(event: Event) {
    // Deterministic capture runs with a fixed input stream: no OS events reach
    // the example (including cursor motion, keyboard, and resize).
    if capture_ignore_input() {
        return
    }
    if g_ctx.desc.event_cb != nil {
        g_ctx.desc.event_cb(&g_ctx, event)
    }
}

// Localized key codes.
Key :: enum i32 {
    Unknown,
    A,
    B,
    C,
    D,
    E,
    F,
    G,
    H,
    I,
    J,
    K,
    L,
    M,
    N,
    O,
    P,
    Q,
    R,
    S,
    T,
    U,
    V,
    W,
    X,
    Y,
    Z,
    Num0,
    Num1,
    Num2,
    Num3,
    Num4,
    Num5,
    Num6,
    Num7,
    Num8,
    Num9,
    Escape,
    L_Control,
    L_Shift,
    L_Alt,
    L_System,
    R_Control,
    R_Shift,
    R_Alt,
    R_System,
    Menu,
    L_Bracket,
    R_Bracket,
    Semicolon,
    Comma,
    Period,
    Apostrophe,
    Slash,
    Backslash,
    Grave,
    Equal,
    Hyphen,
    Space,
    Enter,
    Backspace,
    Tab,
    Page_Up,
    Page_Down,
    End,
    Home,
    Insert,
    Delete,
    Add,
    Subtract,
    Multiply,
    Divide,
    Left,
    Right,
    Up,
    Down,
    Numpad0,
    Numpad1,
    Numpad2,
    Numpad3,
    Numpad4,
    Numpad5,
    Numpad6,
    Numpad7,
    Numpad8,
    Numpad9,
    F1,
    F2,
    F3,
    F4,
    F5,
    F6,
    F7,
    F8,
    F9,
    F10,
    F11,
    F12,
    F13,
    F14,
    F15,
    Pause,
}

KEY_COUNT :: len(Key)

// Scancodes bound to a physical key.
Scancode :: enum i32 {
    Unknown,
    A,
    B,
    C,
    D,
    E,
    F,
    G,
    H,
    I,
    J,
    K,
    L,
    M,
    N,
    O,
    P,
    Q,
    R,
    S,
    T,
    U,
    V,
    W,
    X,
    Y,
    Z,
    Num1,
    Num2,
    Num3,
    Num4,
    Num5,
    Num6,
    Num7,
    Num8,
    Num9,
    Num0,
    Enter,
    Escape,
    Backspace,
    Tab,
    Space,
    Hyphen,
    Equal,
    L_Bracket,
    R_Bracket,
    Backslash,
    Semicolon,
    Apostrophe,
    Grave,
    Comma,
    Period,
    Slash,
    F1,
    F2,
    F3,
    F4,
    F5,
    F6,
    F7,
    F8,
    F9,
    F10,
    F11,
    F12,
    F13,
    F14,
    F15,
    F16,
    F17,
    F18,
    F19,
    F20,
    F21,
    F22,
    F23,
    F24,
    Caps_Lock,
    Print_Screen,
    Scroll_Lock,
    Pause,
    Insert,
    Home,
    Page_Up,
    Delete,
    End,
    Page_Down,
    Right,
    Left,
    Down,
    Up,
    Num_Lock,
    Numpad_Divide,
    Numpad_Multiply,
    Numpad_Minus,
    Numpad_Plus,
    Numpad_Equal,
    Numpad_Enter,
    Numpad_Decimal,
    Numpad1,
    Numpad2,
    Numpad3,
    Numpad4,
    Numpad5,
    Numpad6,
    Numpad7,
    Numpad8,
    Numpad9,
    Numpad0,
    Non_Us_Backslash,
    Application,
    Execute,
    Mode_Change,
    Help,
    Menu,
    Select,
    Redo,
    Undo,
    Cut,
    Copy,
    Paste,
    Volume_Mute,
    Volume_Up,
    Volume_Down,
    Media_Play_Pause,
    Media_Stop,
    Media_Next_Track,
    Media_Previous_Track,
    L_Control,
    L_Shift,
    L_Alt,
    L_System,
    R_Control,
    R_Shift,
    R_Alt,
    R_System,
    Back,
    Forward,
    Refresh,
    Stop,
    Search,
    Favorites,
    Home_Page,
    Launch_Application1,
    Launch_Application2,
    Launch_Mail,
    Launch_Media_Select,
}

SCANCODE_COUNT :: len(Scancode)

Mouse_Button :: enum i32 {
    Unknown,
    Left,
    Middle,
    Right,
    Four,
    Five,
}

// Total number of mouse buttons available.
MOUSE_BUTTON_COUNT :: len(Mouse_Button)
