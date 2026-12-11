//! The Material icons Dazzle uses, by their Material names (see
//! fonts/MaterialIcons-Regular.codepoints). Only these are in the icon
//! font built into the programs: tools/subset_icons.zig makes it, with
//! just their glyphs, from the full font (as Flutter leaves out the icons
//! an app does not use). To use another icon, add its name here.

pub const Icon = enum {
    // Windows' title bars.
    close,
    crop_square,
    filter_none,
    // Controls.
    check,
    arrow_back,
    arrow_forward,
    arrow_upward,
    chevron_right,
    expand_more,
    visibility,
    visibility_off,
    // Files.
    person,
    folder,
    description,
    terminal,
    memory,
    help_outline,
    link,
    link_off,
    lock,
    sort_by_alpha,
    schedule,
    grid_view,
    view_list,
    create_new_folder,
    warning,
    usb,
    content_paste,
    eject,
    // Settings.
    settings,
    wifi,
    lan,
    speed,
    info,
    developer_board,
    settings_input_component,
    language,
    // Settings' Bluetooth page.
    bluetooth,
    // Settings' USB devices.
    keyboard,
    mouse,
    device_hub,
    headphones,
    videocam,
    print,
    sports_esports,
    article,
    wifi_1_bar,
    wifi_2_bar,
    // The network status in the dock.
    signal_wifi_0_bar,
    network_wifi_1_bar,
    network_wifi_2_bar,
    network_wifi_3_bar,
    signal_wifi_4_bar,
    signal_wifi_off,
    wifi_tethering,
    public_off,
    arrow_downward,
    system_update_alt,
    wifi_password,
    // The demo.
    view_in_ar,
    fast_rewind,
    fast_forward,
    pause,
    play_arrow,
    // Settings' apps and updates.
    apps,
    download,
    delete,
    refresh,
    restart_alt,
    // The camera.
    photo_camera,
    no_photography,
    // Motu.
    landscape,
    person_add,
    computer,
    // The Data Logger.
    show_chart,
    fiber_manual_record,
    stop,
    save,
    add,
    zoom_in,
    zoom_out,
    delete_sweep,
    // The text editor, and Files' buttons for it.
    edit_note,
    edit,
    note_add,
    // Maps.
    public,
    layers,
    my_location,
    fullscreen,
    fullscreen_exit,
    // Develop.
    code,
    // Chat.
    chat,
    forum,
    group,
    logout,
    send,
    // Audio and Sound.
    volume_up,
    volume_down,
    volume_mute,
    volume_off,
    speaker,
    tv,
    music_note,
    audio_file,
    // Radio.
    radio,
    // Appearance.
    palette,
    dark_mode,
    light_mode,
    // The dock's quick settings.
    power_settings_new,
    wifi_off,
    // The Display page.
    screen_rotation,
    // The on-screen keyboard.
    keyboard_capslock,
    backspace,
    space_bar,
    keyboard_return,
    keyboard_hide,
};
