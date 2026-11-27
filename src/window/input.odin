package window

Key_Action :: enum u8 {
    Press,
    Release,
}

Key_Action_Flags :: bit_set[Key_Action;u8]

Key_Mod :: enum u8 {
    Shift,
    Ctrl,
    Alt,
    Super,
}

Key_Mod_Flags :: bit_set[Key_Mod;u8]
