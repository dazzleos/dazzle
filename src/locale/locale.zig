//! Languages, keyboards and time zones: which the computer uses
//! (`Settings`, kept in /data/system/locale and chosen in setup and
//! Settings), and what they mean for the apps: the keys' characters
//! (`Keyboard.char`), local time (`TimeZone`), how dates, times and
//! temperatures are written, and the words that differ between languages
//! (`text`).
//!
//! Dazzle's text is written in British English; a language that writes
//! something differently says so in its table (see `text`).
//!
//!     locale.current = locale.load().language;
//!     const label = locale.text("16-bit colour");

const std = @import("std");
const linux = std.os.linux;
pub const timezone = @import("timezone.zig");
pub const TimeZone = timezone.TimeZone;

pub const Language = enum {
    en_us,
    en_gb,
    en_au,
    en_nz,
    en_ca,
    es_es,
    es_mx,
    es_ar,
    es_co,
    es_cl,
    es_pe,
    es_us,
    zh_cn,
    fr_fr,
    fr_ca,
    de_de,
    pt_br,
    pt_pt,
    ja_jp,
    ar_eg,
    /// Māori (te reo Māori), as Aotearoa New Zealand speaks it.
    mi_nz,
    /// Samoan (Gagana Sāmoa).
    sm_ws,
    /// Tongan (lea faka-Tonga).
    to_to,
    /// Hindi (हिन्दी).
    hi_in,
    /// Marathi (मराठी).
    mr_in,
    /// Bengali (বাংলা), in Bangladesh and in India.
    bn_bd,
    bn_in,
    /// Telugu (తెలుగు).
    te_in,
    /// Tamil (தமிழ்).
    ta_in,
    /// Urdu (اردو), as Pakistan writes it.
    ur_pk,
    /// Russian (Русский).
    ru_ru,
    /// Ukrainian (Українська).
    uk_ua,
    /// Turkish (Türkçe).
    tr_tr,
    /// Vietnamese (Tiếng Việt).
    vi_vn,
    /// Indonesian (Bahasa Indonesia).
    id_id,
    /// Italian (Italiano).
    it_it,
    /// Persian (فارسی), as Iran writes it.
    fa_ir,
    /// Punjabi (ਪੰਜਾਬੀ), in Gurmukhi, as India writes it.
    pa_in,
    /// Gujarati (ગુજરાતી).
    gu_in,
    /// Kannada (ಕನ್ನಡ).
    kn_in,
    /// Thai (ไทย).
    th_th,
    /// Malayalam (മലയാളം).
    ml_in,
    /// Odia (ଓଡ଼ିଆ).
    or_in,
    /// Korean (한국어), as South Korea writes it.
    ko_kr,
    /// Swahili (Kiswahili), in Kenya and in Tanzania.
    sw_ke,
    sw_tz,
    /// Polish (Polski).
    pl_pl,
    /// Malay (Bahasa Melayu), as Malaysia writes it.
    ms_my,
    /// Dutch (Nederlands), as the Netherlands speaks it.
    nl_nl,
    /// Romanian (Română).
    ro_ro,
    /// Chinese as Taiwan writes it (Traditional characters).
    zh_tw,
    /// Nepali (नेपाली).
    ne_np,

    /// Its code, as BCP 47 writes it: "en-GB".
    pub fn code(l: Language) []const u8 {
        return switch (l) {
            .en_us => "en-US",
            .en_gb => "en-GB",
            .en_au => "en-AU",
            .en_nz => "en-NZ",
            .en_ca => "en-CA",
            .es_es => "es-ES",
            .es_mx => "es-MX",
            .es_ar => "es-AR",
            .es_co => "es-CO",
            .es_cl => "es-CL",
            .es_pe => "es-PE",
            .es_us => "es-US",
            .zh_cn => "zh-CN",
            .fr_fr => "fr-FR",
            .fr_ca => "fr-CA",
            .de_de => "de-DE",
            .pt_br => "pt-BR",
            .pt_pt => "pt-PT",
            .ja_jp => "ja-JP",
            .ar_eg => "ar-EG",
            .mi_nz => "mi-NZ",
            .sm_ws => "sm-WS",
            .to_to => "to-TO",
            .hi_in => "hi-IN",
            .mr_in => "mr-IN",
            .bn_bd => "bn-BD",
            .bn_in => "bn-IN",
            .te_in => "te-IN",
            .ta_in => "ta-IN",
            .ur_pk => "ur-PK",
            .ru_ru => "ru-RU",
            .uk_ua => "uk-UA",
            .tr_tr => "tr-TR",
            .vi_vn => "vi-VN",
            .id_id => "id-ID",
            .it_it => "it-IT",
            .fa_ir => "fa-IR",
            .pa_in => "pa-IN",
            .gu_in => "gu-IN",
            .kn_in => "kn-IN",
            .th_th => "th-TH",
            .ml_in => "ml-IN",
            .or_in => "or-IN",
            .ko_kr => "ko-KR",
            .sw_ke => "sw-KE",
            .sw_tz => "sw-TZ",
            .pl_pl => "pl-PL",
            .ms_my => "ms-MY",
            .nl_nl => "nl-NL",
            .ro_ro => "ro-RO",
            .zh_tw => "zh-TW",
            .ne_np => "ne-NP",
        };
    }

    /// The language it is a kind of (for its words and ways).
    pub fn family(l: Language) Family {
        return switch (l) {
            .en_us, .en_gb, .en_au, .en_nz, .en_ca => .english,
            .es_es, .es_mx, .es_ar, .es_co, .es_cl, .es_pe, .es_us => .spanish,
            .zh_cn => .chinese,
            .fr_fr, .fr_ca => .french,
            .de_de => .german,
            .pt_br, .pt_pt => .portuguese,
            .ja_jp => .japanese,
            .ar_eg => .arabic,
            .mi_nz => .maori,
            .sm_ws => .samoan,
            .to_to => .tongan,
            .hi_in => .hindi,
            .mr_in => .marathi,
            .bn_bd, .bn_in => .bengali,
            .te_in => .telugu,
            .ta_in => .tamil,
            .ur_pk => .urdu,
            .ru_ru => .russian,
            .uk_ua => .ukrainian,
            .tr_tr => .turkish,
            .vi_vn => .vietnamese,
            .id_id => .indonesian,
            .it_it => .italian,
            .fa_ir => .persian,
            .pa_in => .punjabi,
            .gu_in => .gujarati,
            .kn_in => .kannada,
            .th_th => .thai,
            .ml_in => .malayalam,
            .or_in => .odia,
            .ko_kr => .korean,
            .sw_ke, .sw_tz => .swahili,
            .pl_pl => .polish,
            .ms_my => .malay,
            .nl_nl => .dutch,
            .ro_ro => .romanian,
            .zh_tw => .chinese,
            .ne_np => .nepali,
        };
    }

    /// Written right to left (and its interface laid out so).
    pub fn rightToLeft(l: Language) bool {
        return switch (l.family()) {
            .arabic, .urdu, .persian => true,
            else => false,
        };
    }

    /// The language pack with what is too big for every computer to have
    /// (every character to show, its speech dictionary), if it has one:
    /// the code it is published by.
    pub fn languagePack(l: Language) ?[]const u8 {
        return switch (l) {
            .zh_cn, .zh_tw => "zh",
            .ja_jp => "ja",
            .ru_ru => "ru",
            .ko_kr => "ko",
            else => null,
        };
    }

    /// Spanish (of any country).
    pub fn spanish(l: Language) bool {
        return l.family() == .spanish;
    }

    pub fn fromCode(text_: []const u8) ?Language {
        for (std.enums.values(Language)) |l| if (std.ascii.eqlIgnoreCase(l.code(), text_)) return l;
        return null;
    }

    /// Its name, in itself.
    pub fn name(l: Language) []const u8 {
        return switch (l) {
            .en_us => "English (United States)",
            .en_gb => "English (United Kingdom)",
            .en_au => "English (Australia)",
            .en_nz => "English (New Zealand)",
            .en_ca => "English (Canada)",
            .es_es => "Español (España)",
            .es_mx => "Español (México)",
            .es_ar => "Español (Argentina)",
            .es_co => "Español (Colombia)",
            .es_cl => "Español (Chile)",
            .es_pe => "Español (Perú)",
            .es_us => "Español (Estados Unidos)",
            .zh_cn => "中文（简体）",
            .fr_fr => "Français (France)",
            .fr_ca => "Français (Canada)",
            .de_de => "Deutsch (Deutschland)",
            .pt_br => "Português (Brasil)",
            .pt_pt => "Português (Portugal)",
            .ja_jp => "日本語",
            .ar_eg => "العربية (مصر)",
            .mi_nz => "Te reo Māori",
            .sm_ws => "Gagana Sāmoa",
            .to_to => "Lea faka-Tonga",
            .hi_in => "हिन्दी",
            .mr_in => "मराठी",
            .bn_bd => "বাংলা (বাংলাদেশ)",
            .bn_in => "বাংলা (ভারত)",
            .te_in => "తెలుగు",
            .ta_in => "தமிழ்",
            .ur_pk => "اردو",
            .ru_ru => "Русский",
            .uk_ua => "Українська",
            .tr_tr => "Türkçe",
            .vi_vn => "Tiếng Việt",
            .id_id => "Bahasa Indonesia",
            .it_it => "Italiano",
            .fa_ir => "فارسی",
            .pa_in => "ਪੰਜਾਬੀ",
            .gu_in => "ગુજરાતી",
            .kn_in => "ಕನ್ನಡ",
            .th_th => "ไทย",
            .ml_in => "മലയാളം",
            .or_in => "ଓଡ଼ିଆ",
            .ko_kr => "한국어",
            .sw_ke => "Kiswahili (Kenya)",
            .sw_tz => "Kiswahili (Tanzania)",
            .pl_pl => "Polski",
            .ms_my => "Bahasa Melayu",
            .nl_nl => "Nederlands",
            .ro_ro => "Română",
            .zh_tw => "中文（繁體）",
            .ne_np => "नेपाली",
        };
    }

    /// "Hello" in it (setup's first page greets in every language).
    pub fn hello(l: Language) []const u8 {
        return switch (l.family()) {
            .english => "Hello",
            .spanish => "Hola",
            .chinese => "你好",
            .french => "Bonjour",
            .german => "Hallo",
            .portuguese => "Olá",
            .japanese => "こんにちは",
            .arabic => "مرحبا",
            .maori => "Kia ora",
            .samoan => "Tālofa",
            .tongan => "Mālō e lelei",
            .hindi, .marathi, .nepali => "नमस्ते",
            .bengali => "নমস্কার",
            .telugu => "నమస్కారం",
            .tamil => "வணக்கம்",
            .urdu => "السلام علیکم",
            .russian => "Привет",
            .ukrainian => "Привіт",
            .turkish => "Merhaba",
            .vietnamese => "Xin chào",
            .indonesian => "Halo",
            .italian => "Ciao",
            .persian => "سلام",
            .punjabi => "ਸਤ ਸ੍ਰੀ ਅਕਾਲ",
            .gujarati => "નમસ્તે",
            .kannada => "ನಮಸ್ಕಾರ",
            .thai => "สวัสดี",
            .malayalam => "നമസ്കാരം",
            .odia => "ନମସ୍କାର",
            .korean => "안녕하세요",
            .swahili => "Habari",
            .polish => "Cześć",
            .malay => "Helo",
            .dutch => "Hallo",
            .romanian => "Bună",
        };
    }

    /// Every language, the most spoken first: languages by how many speak
    /// them (English, Chinese, Hindi, Spanish, Arabic, French, Bengali,
    /// Portuguese, Russian, Indonesian, Urdu, Punjabi, German, Japanese,
    /// Marathi, Telugu, Turkish, Vietnamese, Tamil, Korean, Swahili,
    /// Persian, Italian, Gujarati, Thai, Kannada, Malay, Polish, Ukrainian,
    /// Odia, Malayalam, Nepali, Romanian, Dutch),
    /// and each one's places by how many speak it there.
    pub const by_speakers = [_]Language{
        .en_us, .en_gb, .en_ca, .en_au, .en_nz,
        .zh_cn, .zh_tw,
        .hi_in,
        .es_mx, .es_co, .es_es, .es_ar, .es_us, .es_pe, .es_cl,
        .ar_eg,
        .fr_fr, .fr_ca,
        .bn_bd, .bn_in,
        .pt_br, .pt_pt,
        .ru_ru,
        .id_id,
        .ur_pk,
        .pa_in,
        .de_de,
        .ja_jp,
        .mr_in,
        .te_in,
        .tr_tr,
        .vi_vn,
        .ta_in,
        .ko_kr,
        .sw_tz, .sw_ke,
        .fa_ir,
        .it_it,
        .gu_in,
        .th_th,
        .kn_in,
        .ms_my,
        .pl_pl,
        .uk_ua,
        .or_in,
        .ml_in,
        .ne_np,
        .ro_ro,
        .nl_nl,
        .mi_nz,
        .sm_ws,
        .to_to,
    };

    /// Its name in English, for finding it by ("Spanish (Mexico)").
    pub fn englishName(l: Language) []const u8 {
        return switch (l) {
            .es_es => "Spanish (Spain)",
            .es_mx => "Spanish (Mexico)",
            .es_ar => "Spanish (Argentina)",
            .es_co => "Spanish (Colombia)",
            .es_cl => "Spanish (Chile)",
            .es_pe => "Spanish (Peru)",
            .es_us => "Spanish (United States)",
            .zh_cn => "Chinese (Simplified)",
            .fr_fr => "French (France)",
            .fr_ca => "French (Canada)",
            .de_de => "German (Germany)",
            .pt_br => "Portuguese (Brazil)",
            .pt_pt => "Portuguese (Portugal)",
            .ja_jp => "Japanese",
            .ar_eg => "Arabic (Egypt)",
            .mi_nz => "Māori",
            .sm_ws => "Samoan",
            .to_to => "Tongan",
            .hi_in => "Hindi",
            .mr_in => "Marathi",
            .bn_bd => "Bengali (Bangladesh)",
            .bn_in => "Bengali (India)",
            .te_in => "Telugu",
            .ta_in => "Tamil",
            .ur_pk => "Urdu",
            .ru_ru => "Russian",
            .uk_ua => "Ukrainian",
            .tr_tr => "Turkish",
            .vi_vn => "Vietnamese",
            .id_id => "Indonesian",
            .it_it => "Italian",
            .fa_ir => "Persian",
            .pa_in => "Punjabi",
            .gu_in => "Gujarati",
            .kn_in => "Kannada",
            .th_th => "Thai",
            .ml_in => "Malayalam",
            .or_in => "Odia",
            .ko_kr => "Korean",
            .sw_ke => "Swahili (Kenya)",
            .sw_tz => "Swahili (Tanzania)",
            .pl_pl => "Polish",
            .ms_my => "Malay",
            .nl_nl => "Dutch",
            .ro_ro => "Romanian",
            .zh_tw => "Chinese (Traditional)",
            .ne_np => "Nepali",
            else => l.name(),
        };
    }

    /// The time zone most people there are in (or, in a country of
    /// several, its capital's), to start with.
    pub fn timeZone(l: Language) TimeZone {
        return TimeZone.fromName(switch (l) {
            .en_us => "America/New_York",
            .en_gb => "Europe/London",
            .en_au => "Australia/Sydney",
            .en_nz => "Pacific/Auckland",
            .en_ca => "America/Toronto",
            .es_es => "Europe/Madrid",
            .es_mx => "America/Mexico_City",
            .es_ar => "America/Argentina/Buenos_Aires",
            .es_co => "America/Bogota",
            .es_cl => "America/Santiago",
            .es_pe => "America/Lima",
            .es_us => "America/New_York",
            .zh_cn => "Asia/Shanghai",
            .fr_fr => "Europe/Paris",
            .fr_ca => "America/Toronto",
            .de_de => "Europe/Berlin",
            .pt_br => "America/Sao_Paulo",
            .pt_pt => "Europe/Lisbon",
            .ja_jp => "Asia/Tokyo",
            .ar_eg => "Africa/Cairo",
            .mi_nz => "Pacific/Auckland",
            .sm_ws => "Pacific/Apia",
            .to_to => "Pacific/Tongatapu",
            .hi_in, .mr_in, .bn_in, .te_in, .ta_in, .pa_in, .gu_in, .kn_in, .ml_in, .or_in => "Asia/Kolkata",
            .bn_bd => "Asia/Dhaka",
            .th_th => "Asia/Bangkok",
            .ko_kr => "Asia/Seoul",
            .ur_pk => "Asia/Karachi",
            .ru_ru => "Europe/Moscow",
            .uk_ua => "Europe/Kyiv",
            .tr_tr => "Europe/Istanbul",
            .vi_vn => "Asia/Ho_Chi_Minh",
            .id_id => "Asia/Jakarta",
            .it_it => "Europe/Rome",
            .fa_ir => "Asia/Tehran",
            .sw_ke => "Africa/Nairobi",
            .sw_tz => "Africa/Dar_es_Salaam",
            .pl_pl => "Europe/Warsaw",
            .ms_my => "Asia/Kuala_Lumpur",
            .nl_nl => "Europe/Amsterdam",
            .ro_ro => "Europe/Bucharest",
            .zh_tw => "Asia/Taipei",
            .ne_np => "Asia/Kathmandu",
        }) orelse .utc;
    }

    /// The keyboard most people there have.
    /// The keyboards most likely for it, the likeliest (`keyboard`) first:
    /// what setup offers before every keyboard.
    pub fn keyboards(l: Language) []const Keyboard {
        return switch (l) {
            .en_us, .en_ca, .en_au, .en_nz => &.{ .us, .gb },
            .en_gb => &.{ .gb, .us },
            .es_es => &.{ .es, .latam },
            .es_mx, .es_ar, .es_co, .es_cl, .es_pe => &.{ .latam, .es, .us },
            .es_us => &.{ .us, .latam },
            .zh_cn => &.{ .pinyin, .us },
            .fr_fr => &.{ .fr, .us },
            .fr_ca => &.{ .us, .fr },
            .de_de => &.{ .de, .us },
            .pt_br => &.{ .br, .pt, .us },
            .pt_pt => &.{ .pt, .br },
            .ja_jp => &.{ .romaji, .us },
            .ar_eg => &.{ .ar, .us },
            .mi_nz => &.{ .mi, .us },
            .sm_ws => &.{ .sm, .us },
            .to_to => &.{ .to, .us },
            .hi_in, .mr_in => &.{ .deva, .us },
            .bn_bd, .bn_in => &.{ .bn, .us },
            .te_in => &.{ .te, .us },
            .ta_in => &.{ .ta, .us },
            .ur_pk => &.{ .ur, .us },
            .ru_ru => &.{ .ru, .us },
            .uk_ua => &.{ .ua, .ru, .us },
            .tr_tr => &.{ .tr, .us },
            .vi_vn => &.{ .vn, .us },
            .id_id => &.{ .us, .gb },
            .it_it => &.{ .it, .us },
            .fa_ir => &.{ .ir, .us },
            .pa_in => &.{ .pa, .us },
            .gu_in => &.{ .gu, .us },
            .kn_in => &.{ .kn, .us },
            .th_th => &.{ .th, .us },
            .ml_in => &.{ .ml, .us },
            .or_in => &.{ .@"or", .us },
            .ko_kr => &.{ .ko, .us },
            .sw_ke, .sw_tz, .ms_my => &.{ .us, .gb },
            .pl_pl => &.{ .pl, .us },
            .nl_nl => &.{ .us_intl, .us },
            .ro_ro => &.{ .ro, .us },
            .zh_tw => &.{ .zhuyin, .us },
            .ne_np => &.{ .np, .deva, .us },
        };
    }

    pub fn keyboard(l: Language) Keyboard {
        return switch (l) {
            .en_gb => .gb,
            .es_es => .es,
            .es_mx, .es_ar, .es_co, .es_cl, .es_pe => .latam,
            .zh_cn => .pinyin,
            .fr_fr => .fr,
            .de_de => .de,
            .pt_br => .br,
            .pt_pt => .pt,
            .ja_jp => .romaji,
            .ar_eg => .ar,
            .mi_nz => .mi,
            .sm_ws => .sm,
            .to_to => .to,
            .hi_in, .mr_in => .deva,
            .bn_bd, .bn_in => .bn,
            .te_in => .te,
            .ta_in => .ta,
            .ur_pk => .ur,
            .ru_ru => .ru,
            .uk_ua => .ua,
            .tr_tr => .tr,
            .vi_vn => .vn,
            .it_it => .it,
            .fa_ir => .ir,
            .pa_in => .pa,
            .gu_in => .gu,
            .kn_in => .kn,
            .th_th => .th,
            .ml_in => .ml,
            .or_in => .@"or",
            .ko_kr => .ko,
            .pl_pl => .pl,
            .nl_nl => .us_intl,
            .ro_ro => .ro,
            .zh_tw => .zhuyin,
            .ne_np => .np,
            // Canada's French keyboard is QWERTY: the US one, to start.
            else => .us,
        };
    }

    pub const Clock = enum {
        /// 18:05
        @"24_hour",
        /// 6:05 PM
        @"12_hour_upper",
        /// 6:05 pm
        @"12_hour_lower",
        /// 6:05 p. m.
        @"12_hour_spanish",
        /// 6:05 م
        @"12_hour_arabic",
        /// 오후 6:05
        @"12_hour_korean",
        /// 6:05 PTG
        @"12_hour_malay",
        /// 下午6:05
        @"12_hour_chinese",
    };

    pub fn clock(l: Language) Clock {
        return switch (l) {
            .en_gb, .es_es, .es_ar, .es_cl, .zh_cn, .fr_fr, .fr_ca, .de_de, .pt_br, .pt_pt, .ja_jp => .@"24_hour",
            .en_us, .en_ca => .@"12_hour_upper",
            .en_au, .en_nz, .mi_nz, .sm_ws, .to_to, .hi_in => .@"12_hour_lower",
            .mr_in, .bn_bd, .bn_in, .te_in, .ta_in, .ur_pk, .pa_in, .gu_in, .kn_in, .ml_in, .or_in, .ne_np => .@"12_hour_upper",
            .ru_ru, .uk_ua, .tr_tr, .vi_vn, .id_id, .it_it, .fa_ir => .@"24_hour",
            .sw_ke, .sw_tz, .pl_pl, .nl_nl, .ro_ro, .th_th => .@"24_hour",
            .ms_my => .@"12_hour_malay",
            .ko_kr => .@"12_hour_korean",
            .zh_tw => .@"12_hour_chinese",
            .es_mx, .es_co, .es_pe, .es_us => .@"12_hour_spanish",
            .ar_eg => .@"12_hour_arabic",
        };
    }

    /// Dates with the month first: "Oct 7" rather than "7 Oct".
    pub fn monthFirst(l: Language) bool {
        return l == .en_us or l == .en_ca;
    }

    /// Temperatures in Fahrenheit.
    pub fn fahrenheit(l: Language) bool {
        return l == .en_us or l == .es_us;
    }
};

/// The keyboard layouts: which character each key types (by Linux key
/// code), alone, with Shift, and with AltGr (the right Alt).
pub const Keyboard = enum {
    us,
    gb,
    es,
    latam,
    /// A US keyboard, typing Chinese through kete's pinyin input method.
    pinyin,
    fr,
    de,
    br,
    pt,
    /// A US keyboard, typing Japanese through kete's romaji input method.
    romaji,
    /// Arabic (the standard layout, with Western digits).
    ar,
    /// Māori: a US keyboard, AltGr and a vowel typing it with a macron (ā),
    /// with Shift too its capital (Ā), as XKB's "mao" does.
    mi,
    /// Samoan and Tongan: a US keyboard whose apostrophe key types the
    /// ʻokina (AltGr, the apostrophe), AltGr and a vowel typing it with a
    /// macron, as Microsoft's are.
    sm,
    to,
    /// Hindi's and Marathi's: InScript (XKB's "in(deva)"), with Western
    /// digits (AltGr, Devanagari's); AltGr and the space bar, a zero-width
    /// non-joiner (and with Shift, a joiner), as each InScript one has.
    deva,
    /// Bengali's: InScript (XKB's "in(ben)").
    bn,
    /// Telugu's: InScript (XKB's "in(tel)").
    te,
    /// Tamil's: InScript (XKB's "in(tam)").
    ta,
    /// Urdu's: the phonetic layout (XKB's "pk"), with Western digits.
    ur,
    /// Russian's: ЙЦУКЕН (XKB's "ru").
    ru,
    /// Ukrainian's (XKB's "ua"): ЙЦУКЕН with і, ї, є and ґ.
    ua,
    /// Turkish Q (XKB's "tr"): ı and İ, ğ, ü, ş, ö and ç.
    tr,
    /// Vietnamese (XKB's "vn"): ă â ê ô đ on the digits (AltGr, the
    /// digits), ư and ơ, and the tones as dead keys before the vowel.
    vn,
    /// Italian (XKB's "it"): è é ò à ù ì and ç.
    it,
    /// Persian (XKB's "ir"), with Western digits (AltGr, Persian's).
    ir,
    /// Punjabi's: InScript (XKB's "in(guru)"), with Western digits (AltGr,
    /// Gurmukhi's), and the minus key's visarga on Shift.
    pa,
    /// Gujarati's: InScript (XKB's "in(guj)").
    gu,
    /// Kannada's: InScript (XKB's "in(kan)"), with Western digits (AltGr,
    /// Kannada's), and the minus key's visarga on Shift.
    kn,
    /// Malayalam's: InScript (XKB's "in(mal)"), with Western digits (AltGr,
    /// Malayalam's).
    ml,
    /// Odia's: InScript (XKB's "in(ori)"), with Western digits (AltGr,
    /// Odia's), and the minus key's visarga on Shift.
    @"or",
    /// Thai's: Kedmanee (XKB's "th"), AltGr+Space a zero-width space (where
    /// a line may break between words).
    th,
    /// Korean: the 2-set (Dubeolsik) keyboard, its letters made into
    /// syllables by the shell's input method (see its hangul.zig).
    ko,
    /// Polish programmer's (XKB's "pl"): the US keyboard, AltGr typing
    /// ą ć ę ł ń ó ś ź ż (and with Shift their capitals), and €.
    pl,
    /// Romanian standard (XKB's "ro(std)"): ă î â ș ț where the US
    /// keyboard has [ ] \ ; ' (AltGr typing those), „ and ”.
    ro,
    /// US international, with AltGr dead keys (XKB's "us(altgr-intl)"):
    /// the US keyboard, AltGr typing é ë ï ö ü and the like, and the
    /// accents (´ ¨ ` ~ ^) as dead keys.
    us_intl,
    /// Zhuyin (Bopomofo), Taiwan's standard (Dai-Chien) keyboard: its keys
    /// type the symbols, made into Traditional characters by the shell's
    /// input method (see its input_method.zig).
    zhuyin,
    /// Nepali (XKB's "np"): Devanagari's letters where they sound like the
    /// US keyboard's (क on K, र on R), with Western digits (AltGr,
    /// Nepali's).
    np,

    pub fn name(k: Keyboard) []const u8 {
        return switch (k) {
            .us => "English (US)",
            .gb => "English (UK)",
            .es => "Español (España)",
            .latam => "Español (Latinoamérica)",
            .pinyin => "中文（拼音）",
            .fr => "Français (AZERTY)",
            .de => "Deutsch (QWERTZ)",
            .br => "Português (Brasil, ABNT2)",
            .pt => "Português (Portugal)",
            .romaji => "日本語（ローマ字）",
            .ar => "العربية",
            .mi => "Māori",
            .sm => "Gagana Sāmoa",
            .to => "Lea faka-Tonga",
            .deva => "देवनागरी (इनस्क्रिप्ट)",
            .bn => "বাংলা (ইনস্ক্রিপ্ট)",
            .te => "తెలుగు (ఇన్‌స్క్రిప్ట్)",
            .ta => "தமிழ் (இன்ஸ்கிரிப்ட்)",
            .ur => "اردو (صوتی)",
            .ru => "Русская",
            .ua => "Українська",
            .tr => "Türkçe Q",
            .vn => "Tiếng Việt",
            .it => "Italiano",
            .ir => "فارسی",
            .pa => "ਪੰਜਾਬੀ (ਇਨਸਕ੍ਰਿਪਟ)",
            .gu => "ગુજરાતી (ઇનસ્ક્રિપ્ટ)",
            .kn => "ಕನ್ನಡ (ಇನ್‌ಸ್ಕ್ರಿಪ್ಟ್)",
            .th => "ไทย (เกษมณี)",
            .ml => "മലയാളം (ഇൻസ്ക്രിപ്റ്റ്)",
            .@"or" => "ଓଡ଼ିଆ (ଇନସ୍କ୍ରିପ୍ଟ)",
            .ko => "한국어 (두벌식)",
            .pl => "Polski (programisty)",
            .ro => "Română (standard)",
            .us_intl => "English (US, international)",
            .zhuyin => "中文（注音）",
            .np => "नेपाली",
        };
    }

    /// Whether its keyboards are ISO's shape (an extra key beside the left
    /// Shift, and a tall Enter), as Europe's and Latin America's are,
    /// rather than ANSI's (as the US's).
    pub fn iso(k: Keyboard) bool {
        return switch (k) {
            .gb, .es, .latam, .fr, .de, .br, .pt, .tr, .it, .ro => true,
            .us, .pinyin, .romaji, .ar, .mi, .sm, .to, .deva, .bn, .te, .ta, .ur, .ru, .ua, .vn, .ir, .pa, .gu, .kn, .ml, .@"or", .th, .ko, .pl, .us_intl, .zhuyin, .np => false,
        };
    }

    /// The language pack with its full input method (see the shell's
    /// ime.zig), or the characters its input method offers, if it has one:
    /// the code it is published by.
    pub fn languagePack(k: Keyboard) ?[]const u8 {
        return switch (k) {
            .romaji => "ja",
            .pinyin, .zhuyin => "zh",
            // every syllable it can make, to show
            .ko => "ko",
            else => null,
        };
    }

    /// Its XKB name.
    pub fn code(k: Keyboard) []const u8 {
        return @tagName(k);
    }

    pub fn fromCode(text_: []const u8) ?Keyboard {
        return std.meta.stringToEnum(Keyboard, text_);
    }

    /// The keys that type characters, and what they type.
    pub fn keys(k: Keyboard) []const Key {
        return switch (k) {
            .us => &us_keys,
            .gb => &gb_keys,
            .es => &es_keys,
            .latam => &latam_keys,
            .pinyin => &us_keys,
            .fr => &fr_keys,
            .de => &de_keys,
            .br => &br_keys,
            .pt => &pt_keys,
            .romaji => &us_keys,
            .ar => &ar_keys,
            .mi => &mi_keys,
            .sm, .to => &polynesian_keys,
            .deva => &deva_keys,
            .bn => &beng_keys,
            .te => &telu_keys,
            .ta => &taml_keys,
            .ur => &ur_keys,
            .ru => &ru_keys,
            .ua => &ua_keys,
            .tr => &tr_keys,
            .vn => &vn_keys,
            .it => &it_keys,
            .ir => &ir_keys,
            .pa => &guru_keys,
            .gu => &gujr_keys,
            .kn => &knda_keys,
            .th => &thai_keys,
            .ml => &mlym_keys,
            .@"or" => &orya_keys,
            .ko => &ko_keys,
            .pl => &pl_keys,
            .ro => &ro_keys,
            .us_intl => &us_intl_keys,
            .zhuyin => &zhuyin_keys,
            .np => &np_keys,
        };
    }

    /// The character a key types, if it types one. Caps Lock shifts
    /// letters only.
    pub fn char(k: Keyboard, key_code: u32, shift: bool, caps: bool, altgr: bool) ?u21 {
        for (k.keys()) |key| if (key.code == key_code) {
            if (altgr) {
                // A letter's capital with Shift (or Caps Lock), if it has one.
                const shifted = key.altgr_shifted orelse return key.altgr;
                return if (shift != (caps and key.capsLetter())) shifted else key.altgr;
            }
            const letter = key.capsLetter();
            const up = if (letter) shift != caps else shift;
            return if (up) key.shifted else key.plain;
        };
        if (altgr) return null;
        return switch (key_code) {
            55 => '*',
            71 => '7',
            72 => '8',
            73 => '9',
            74 => '-',
            75 => '4',
            76 => '5',
            77 => '6',
            78 => '+',
            79 => '1',
            80 => '2',
            81 => '3',
            82 => '0',
            83 => '.',
            98 => '/',
            117 => '=',
            else => null,
        };
    }
};

pub const Key = struct {
    code: u8,
    plain: u21,
    shifted: u21,
    altgr: ?u21 = null,
    /// With AltGr and Shift, if not the same as with AltGr alone.
    altgr_shifted: ?u21 = null,

    /// Whether Caps Lock types it as with Shift: a letter, its capital with
    /// Shift (not ç on a French keyboard, which types 9).
    pub fn capsLetter(k: Key) bool {
        // Turkish's i and ı: İ and I
        if (k.plain == 'i' and k.shifted == 'İ') return true;
        if (k.plain == 'ı' and k.shifted == 'I') return true;
        return k.shifted != k.plain and capital(k.plain) == k.shifted;
    }
};

/// The keys of a US keyboard's rows, by Linux key code.
fn row(comptime first: u8, comptime plain: []const u8, comptime shifted: []const u8) [codepoints(plain).len]Key {
    const p = codepoints(plain);
    const s = codepoints(shifted);
    var out: [p.len]Key = undefined;
    for (&out, p, s, 0..) |*k, pc, sc, i| k.* = .{ .code = first + i, .plain = pc, .shifted = sc };
    return out;
}

/// The capital of a small letter (Latin, Vietnamese's, Cyrillic), or the
/// letter itself.
pub fn capital(c: u21) u21 {
    return switch (c) {
        'a'...'z', 0xe0...0xf6, 0xf8...0xfe, 0x430...0x44f => c - 32,
        0x450...0x45f => c - 80, // ё і ї є ...
        0xff => 0x178,
        // Latin Extended-A's pairs: capital, then small
        0x101...0x137, 0x14b...0x177 => if (c % 2 == 1) c - 1 else c,
        0x13a...0x148, 0x17a...0x17e => if (c % 2 == 0) c - 1 else c,
        0x1a1, 0x1b0, 0x491 => c - 1, // ơ ư ґ
        0x219, 0x21b => c - 1, // ș ț
        0x1ea1...0x1ef9 => if (c % 2 == 1) c - 1 else c, // Vietnamese's
        else => c,
    };
}

/// The character that stands for language pack `code` (as its icon): one
/// written in that language and no other Dazzle has. (Here, so the cut
/// down fonts have them.)
pub fn packSymbol(code: []const u8) ?[]const u8 {
    const symbols = [_]struct { []const u8, []const u8 }{
        .{ "ja", "あ" }, // hiragana
        .{ "zh", "汉" }, // simplified (Japanese writes 漢)
        .{ "ko", "한" }, // Hangul
        .{ "ru", "Ы" }, // not Ukrainian's
    };
    for (symbols) |s| if (std.mem.eql(u8, s[0], code)) return s[1];
    return null;
}

test packSymbol {
    try std.testing.expectEqualStrings("あ", packSymbol("ja").?);
    try std.testing.expectEqualStrings("Ы", packSymbol("ru").?);
    try std.testing.expect(packSymbol("en") == null);
}

/// `chars`'s characters (it is UTF-8).
fn codepoints(comptime chars: []const u8) [std.unicode.utf8CountCodepoints(chars) catch unreachable]u21 {
    var out: [std.unicode.utf8CountCodepoints(chars) catch unreachable]u21 = undefined;
    var it = (std.unicode.Utf8View.init(chars) catch unreachable).iterator();
    var i: usize = 0;
    while (it.nextCodepoint()) |c| : (i += 1) out[i] = c;
    return out;
}

const us_keys = row(2, "1234567890-=", "!@#$%^&*()_+") ++
    row(16, "qwertyuiop[]", "QWERTYUIOP{}") ++
    row(30, "asdfghjkl;'`", "ASDFGHJKL:\"~") ++
    [_]Key{.{ .code = 43, .plain = '\\', .shifted = '|' }} ++
    row(44, "zxcvbnm,./", "ZXCVBNM<>?") ++
    [_]Key{
        .{ .code = 57, .plain = ' ', .shifted = ' ' },
        // The key beside the left Shift, on keyboards that have one.
        .{ .code = 86, .plain = '<', .shifted = '>' },
    };

/// The standard Arabic keyboard (XKB's "ara"), with Western digits: Arabic
/// letters, and with Shift the harakat and punctuation. Lam-alef, a key of
/// its own, types its ligature's presentation form (one character here).
const ar_keys = blk: {
    @setEvalBranchQuota(20_000);
    break :blk row(2, "1234567890-=", "!@#$%^&*()_+") ++
    row(16, "ضصثقفغعهخحجد", "\u{064E}\u{064B}\u{064F}\u{064C}\u{FEF9}إ‘÷×؛<>") ++
    row(30, "شسيبلاتنمكطذ", "\u{0650}\u{064D}][\u{FEF7}أـ،/:\"\u{0651}") ++
    [_]Key{.{ .code = 43, .plain = '\\', .shifted = '|' }} ++
    row(44, "ئءؤر\u{FEFB}ىةوزظ", "~\u{0652}}{\u{FEF5}آ’,.؟") ++
    [_]Key{
        .{ .code = 57, .plain = ' ', .shifted = ' ' },
        .{ .code = 86, .plain = '<', .shifted = '>' },
    };
};

/// The Māori keyboard: the US one, AltGr with a vowel typing it with a
/// macron.
const mi_keys = blk: {
    var keys = us_keys;
    for (&keys) |*k| {
        const macron: ?[2]u21 = switch (k.code) {
            30 => .{ 'ā', 'Ā' },
            18 => .{ 'ē', 'Ē' },
            23 => .{ 'ī', 'Ī' },
            24 => .{ 'ō', 'Ō' },
            22 => .{ 'ū', 'Ū' },
            else => null,
        };
        if (macron) |m| {
            k.altgr = m[0];
            k.altgr_shifted = m[1];
        }
    }
    break :blk keys;
};

/// Samoan's and Tongan's keyboard: Māori's, the apostrophe key typing
/// the ʻokina (fakauʻa in Tongan), and with AltGr the apostrophe.
const polynesian_keys = blk: {
    var keys = mi_keys;
    for (&keys) |*k| if (k.code == 40) {
        k.plain = 'ʻ';
        k.altgr = '\'';
    };
    break :blk keys;
};

/// The InScript keyboards and Urdu's, from XKB's: what a key types alone,
/// with Shift, with AltGr, and with both. Keys XKB leaves out type as the
/// US keyboard's do; the digits are Western, AltGr typing the script's.
const deva_keys = [_]Key{
    .{ .code = 2, .plain = '1', .shifted = 'ऍ', .altgr = '१' },
    .{ .code = 3, .plain = '2', .shifted = '\u{0945}', .altgr = '२' },
    .{ .code = 4, .plain = '3', .shifted = '#', .altgr = '३' },
    .{ .code = 5, .plain = '4', .shifted = '$', .altgr = '४' },
    .{ .code = 6, .plain = '5', .shifted = '%', .altgr = '५' },
    .{ .code = 7, .plain = '6', .shifted = '^', .altgr = '६' },
    .{ .code = 8, .plain = '7', .shifted = '&', .altgr = '७' },
    .{ .code = 9, .plain = '8', .shifted = '*', .altgr = '८' },
    .{ .code = 10, .plain = '9', .shifted = '(', .altgr = '९' },
    .{ .code = 11, .plain = '0', .shifted = ')', .altgr = '०' },
    .{ .code = 12, .plain = '-', .shifted = '\u{0903}', .altgr = '-', .altgr_shifted = '_' },
    .{ .code = 13, .plain = '\u{0943}', .shifted = 'ऋ', .altgr = '\u{0944}', .altgr_shifted = 'ॠ' },
    .{ .code = 16, .plain = '\u{094C}', .shifted = 'औ' },
    .{ .code = 17, .plain = '\u{0948}', .shifted = 'ऐ' },
    .{ .code = 18, .plain = '\u{093E}', .shifted = 'आ' },
    .{ .code = 19, .plain = '\u{0940}', .shifted = 'ई', .altgr = '\u{0963}', .altgr_shifted = 'ॡ' },
    .{ .code = 20, .plain = '\u{0942}', .shifted = 'ऊ' },
    .{ .code = 21, .plain = 'ब', .shifted = 'भ' },
    .{ .code = 22, .plain = 'ह', .shifted = 'ङ' },
    .{ .code = 23, .plain = 'ग', .shifted = 'घ', .altgr = 'ग़' },
    .{ .code = 24, .plain = 'द', .shifted = 'ध' },
    .{ .code = 25, .plain = 'ज', .shifted = 'झ', .altgr = 'ज़' },
    .{ .code = 26, .plain = 'ड', .shifted = 'ढ', .altgr = 'ड़', .altgr_shifted = 'ढ़' },
    .{ .code = 27, .plain = '\u{093C}', .shifted = 'ञ' },
    .{ .code = 30, .plain = '\u{094B}', .shifted = 'ओ' },
    .{ .code = 31, .plain = '\u{0947}', .shifted = 'ए' },
    .{ .code = 32, .plain = '\u{094D}', .shifted = 'अ' },
    .{ .code = 33, .plain = '\u{093F}', .shifted = 'इ', .altgr = '\u{0962}', .altgr_shifted = 'ऌ' },
    .{ .code = 34, .plain = '\u{0941}', .shifted = 'उ' },
    .{ .code = 35, .plain = 'प', .shifted = 'फ', .altgr_shifted = 'फ़' },
    .{ .code = 36, .plain = 'र', .shifted = 'ऱ' },
    .{ .code = 37, .plain = 'क', .shifted = 'ख', .altgr = 'क़', .altgr_shifted = 'ख़' },
    .{ .code = 38, .plain = 'त', .shifted = 'थ' },
    .{ .code = 39, .plain = 'च', .shifted = 'छ', .altgr = '\u{0952}' },
    .{ .code = 40, .plain = 'ट', .shifted = 'ठ', .altgr_shifted = '\u{0951}' },
    .{ .code = 41, .plain = '\u{094A}', .shifted = 'ऒ', .altgr = '`', .altgr_shifted = '~' },
    .{ .code = 43, .plain = '\u{0949}', .shifted = 'ऑ', .altgr = '\\', .altgr_shifted = '|' },
    .{ .code = 44, .plain = '\u{0946}', .shifted = 'ऎ', .altgr = '\u{0953}' },
    .{ .code = 45, .plain = '\u{0902}', .shifted = '\u{0901}', .altgr_shifted = 'ॐ' },
    .{ .code = 46, .plain = 'म', .shifted = 'ण', .altgr = '\u{0954}' },
    .{ .code = 47, .plain = 'न', .shifted = 'ऩ' },
    .{ .code = 48, .plain = 'व', .shifted = 'ऴ' },
    .{ .code = 49, .plain = 'ल', .shifted = 'ळ' },
    .{ .code = 50, .plain = 'स', .shifted = 'श' },
    .{ .code = 51, .plain = ',', .shifted = 'ष', .altgr = '॰' },
    .{ .code = 52, .plain = '.', .shifted = '।', .altgr = '॥', .altgr_shifted = 'ऽ' },
    .{ .code = 53, .plain = 'य', .shifted = 'य़', .altgr = '/', .altgr_shifted = '?' },
    .{ .code = 57, .plain = ' ', .shifted = ' ', .altgr = '\u{200C}', .altgr_shifted = '\u{200D}' },
    .{ .code = 86, .plain = '<', .shifted = '>' },
};

const beng_keys = [_]Key{
    .{ .code = 2, .plain = '1', .shifted = '!', .altgr = '১' },
    .{ .code = 3, .plain = '2', .shifted = '@', .altgr = '২' },
    .{ .code = 4, .plain = '3', .shifted = '#', .altgr = '৩' },
    .{ .code = 5, .plain = '4', .shifted = '$', .altgr = '৪' },
    .{ .code = 6, .plain = '5', .shifted = '%', .altgr = '৫' },
    .{ .code = 7, .plain = '6', .shifted = '^', .altgr = '৬' },
    .{ .code = 8, .plain = '7', .shifted = '&', .altgr = '৭' },
    .{ .code = 9, .plain = '8', .shifted = '*', .altgr = '৮' },
    .{ .code = 10, .plain = '9', .shifted = '(', .altgr = '৯' },
    .{ .code = 11, .plain = '0', .shifted = ')', .altgr = '০' },
    .{ .code = 12, .plain = '-', .shifted = '\u{0983}' },
    .{ .code = 13, .plain = 'ঋ', .shifted = '\u{09C3}' },
    .{ .code = 16, .plain = '\u{09CC}', .shifted = 'ঔ' },
    .{ .code = 17, .plain = '\u{09C8}', .shifted = 'ঐ' },
    .{ .code = 18, .plain = '\u{09BE}', .shifted = 'আ' },
    .{ .code = 19, .plain = '\u{09C0}', .shifted = 'ঈ' },
    .{ .code = 20, .plain = '\u{09C2}', .shifted = 'ঊ' },
    .{ .code = 21, .plain = 'ব', .shifted = 'ভ' },
    .{ .code = 22, .plain = 'হ', .shifted = 'ঙ' },
    .{ .code = 23, .plain = 'গ', .shifted = 'ঘ' },
    .{ .code = 24, .plain = 'দ', .shifted = 'ধ' },
    .{ .code = 25, .plain = 'জ', .shifted = 'ঝ' },
    .{ .code = 26, .plain = 'ড', .shifted = 'ঢ' },
    .{ .code = 27, .plain = '\u{09BC}', .shifted = 'ঞ' },
    .{ .code = 30, .plain = '\u{09CB}', .shifted = 'ও' },
    .{ .code = 31, .plain = '\u{09C7}', .shifted = 'এ' },
    .{ .code = 32, .plain = '\u{09CD}', .shifted = 'অ' },
    .{ .code = 33, .plain = '\u{09BF}', .shifted = 'ই' },
    .{ .code = 34, .plain = '\u{09C1}', .shifted = 'উ' },
    .{ .code = 35, .plain = 'প', .shifted = 'ফ' },
    .{ .code = 36, .plain = 'র', .shifted = 'ঢ়' },
    .{ .code = 37, .plain = 'ক', .shifted = 'খ' },
    .{ .code = 38, .plain = 'ত', .shifted = 'থ' },
    .{ .code = 39, .plain = 'চ', .shifted = 'ছ' },
    .{ .code = 40, .plain = 'ট', .shifted = 'ঠ' },
    .{ .code = 41, .plain = '`', .shifted = '~' },
    .{ .code = 43, .plain = '\\', .shifted = '|' },
    .{ .code = 44, .plain = 'z', .shifted = 'Z' },
    .{ .code = 45, .plain = '\u{0982}', .shifted = '\u{0981}' },
    .{ .code = 46, .plain = 'ম', .shifted = 'ণ' },
    .{ .code = 47, .plain = 'ন', .shifted = 'ন' },
    .{ .code = 48, .plain = 'ব', .shifted = 'ব' },
    .{ .code = 49, .plain = 'ল', .shifted = 'ল' },
    .{ .code = 50, .plain = 'স', .shifted = 'শ' },
    .{ .code = 51, .plain = ',', .shifted = 'ষ' },
    .{ .code = 52, .plain = '.', .shifted = '।' },
    .{ .code = 53, .plain = 'য়', .shifted = 'য' },
    .{ .code = 57, .plain = ' ', .shifted = ' ', .altgr = '\u{200C}', .altgr_shifted = '\u{200D}' },
    .{ .code = 86, .plain = '<', .shifted = '>' },
};

const telu_keys = [_]Key{
    .{ .code = 2, .plain = '1', .shifted = '!', .altgr = '౧' },
    .{ .code = 3, .plain = '2', .shifted = '@', .altgr = '౨' },
    .{ .code = 4, .plain = '3', .shifted = '#', .altgr = '౩' },
    .{ .code = 5, .plain = '4', .shifted = '$', .altgr = '౪' },
    .{ .code = 6, .plain = '5', .shifted = '%', .altgr = '౫' },
    .{ .code = 7, .plain = '6', .shifted = '^', .altgr = '౬' },
    .{ .code = 8, .plain = '7', .shifted = '&', .altgr = '౭' },
    .{ .code = 9, .plain = '8', .shifted = '*', .altgr = '౮' },
    .{ .code = 10, .plain = '9', .shifted = '(', .altgr = '౯' },
    .{ .code = 11, .plain = '0', .shifted = ')', .altgr = '౦' },
    .{ .code = 12, .plain = '\u{0C03}', .shifted = '_' },
    .{ .code = 13, .plain = '\u{0C43}', .shifted = 'ఋ' },
    .{ .code = 16, .plain = '\u{0C4C}', .shifted = 'ఔ' },
    .{ .code = 17, .plain = '\u{0C48}', .shifted = 'ఐ' },
    .{ .code = 18, .plain = '\u{0C3E}', .shifted = 'ఆ' },
    .{ .code = 19, .plain = '\u{0C40}', .shifted = 'ఈ' },
    .{ .code = 20, .plain = '\u{0C42}', .shifted = 'ఊ' },
    .{ .code = 21, .plain = 'బ', .shifted = 'భ' },
    .{ .code = 22, .plain = 'హ', .shifted = 'ఙ' },
    .{ .code = 23, .plain = 'గ', .shifted = 'ఘ' },
    .{ .code = 24, .plain = 'ద', .shifted = 'ధ' },
    .{ .code = 25, .plain = 'జ', .shifted = 'ఝ' },
    .{ .code = 26, .plain = 'డ', .shifted = 'ఢ' },
    .{ .code = 27, .plain = 'ఞ', .shifted = 'ఞ' },
    .{ .code = 30, .plain = '\u{0C4B}', .shifted = 'ఓ' },
    .{ .code = 31, .plain = '\u{0C47}', .shifted = 'ఏ' },
    .{ .code = 32, .plain = '\u{0C4D}', .shifted = 'అ' },
    .{ .code = 33, .plain = '\u{0C3F}', .shifted = 'ఇ' },
    .{ .code = 34, .plain = '\u{0C41}', .shifted = 'ఉ' },
    .{ .code = 35, .plain = 'ప', .shifted = 'ఫ' },
    .{ .code = 36, .plain = 'ర', .shifted = 'ఱ' },
    .{ .code = 37, .plain = 'క', .shifted = 'ఖ' },
    .{ .code = 38, .plain = 'త', .shifted = 'థ' },
    .{ .code = 39, .plain = 'చ', .shifted = 'ఛ' },
    .{ .code = 40, .plain = 'ట', .shifted = 'ఠ' },
    .{ .code = 41, .plain = '\u{0C4A}', .shifted = 'ఒ' },
    .{ .code = 43, .plain = '\\', .shifted = '|' },
    .{ .code = 44, .plain = '\u{0C46}', .shifted = 'ఎ' },
    .{ .code = 45, .plain = '\u{0C02}', .shifted = '\u{0C01}' },
    .{ .code = 46, .plain = 'మ', .shifted = 'ణ' },
    .{ .code = 47, .plain = 'న', .shifted = 'న' },
    .{ .code = 48, .plain = 'వ', .shifted = 'వ' },
    .{ .code = 49, .plain = 'ల', .shifted = 'ళ' },
    .{ .code = 50, .plain = 'స', .shifted = 'శ' },
    .{ .code = 51, .plain = ',', .shifted = 'ష' },
    .{ .code = 52, .plain = '.', .shifted = '>' },
    .{ .code = 53, .plain = 'య', .shifted = '@' },
    .{ .code = 57, .plain = ' ', .shifted = ' ', .altgr = '\u{200C}', .altgr_shifted = '\u{200D}' },
    .{ .code = 86, .plain = '<', .shifted = '>' },
};

const taml_keys = [_]Key{
    .{ .code = 2, .plain = '1', .shifted = '!' },
    .{ .code = 3, .plain = '2', .shifted = '@' },
    .{ .code = 4, .plain = '3', .shifted = '#' },
    .{ .code = 5, .plain = '4', .shifted = '₹' },
    .{ .code = 6, .plain = '5', .shifted = '%' },
    .{ .code = 7, .plain = '6', .shifted = '^' },
    .{ .code = 8, .plain = '7', .shifted = '&' },
    .{ .code = 9, .plain = '8', .shifted = '*' },
    .{ .code = 10, .plain = '9', .shifted = '(' },
    .{ .code = 11, .plain = '0', .shifted = ')' },
    .{ .code = 12, .plain = '-', .shifted = 'ஃ' },
    .{ .code = 13, .plain = '=', .shifted = '+' },
    .{ .code = 16, .plain = '\u{0BCC}', .shifted = 'ஔ' },
    .{ .code = 17, .plain = '\u{0BC8}', .shifted = 'ஐ' },
    .{ .code = 18, .plain = '\u{0BBE}', .shifted = 'ஆ' },
    .{ .code = 19, .plain = '\u{0BC0}', .shifted = 'ஈ' },
    .{ .code = 20, .plain = '\u{0BC2}', .shifted = 'ஊ' },
    .{ .code = 21, .plain = 'y', .shifted = 'Y' },
    .{ .code = 22, .plain = 'ஹ', .shifted = 'ங' },
    .{ .code = 23, .plain = 'i', .shifted = 'I' },
    .{ .code = 24, .plain = 'o', .shifted = 'O' },
    .{ .code = 25, .plain = 'ஜ', .shifted = 'ஜ' },
    .{ .code = 26, .plain = '[', .shifted = '{' },
    .{ .code = 27, .plain = 'ஞ', .shifted = 'ஞ' },
    .{ .code = 30, .plain = '\u{0BCB}', .shifted = 'ஓ' },
    .{ .code = 31, .plain = '\u{0BC7}', .shifted = 'ஏ' },
    .{ .code = 32, .plain = '\u{0BCD}', .shifted = 'அ' },
    .{ .code = 33, .plain = '\u{0BBF}', .shifted = 'இ' },
    .{ .code = 34, .plain = '\u{0BC1}', .shifted = 'உ' },
    .{ .code = 35, .plain = 'ப', .shifted = 'ப' },
    .{ .code = 36, .plain = 'ர', .shifted = 'ற' },
    .{ .code = 37, .plain = 'க', .shifted = 'க' },
    .{ .code = 38, .plain = 'த', .shifted = 'த' },
    .{ .code = 39, .plain = 'ச', .shifted = 'ச' },
    .{ .code = 40, .plain = 'ட', .shifted = 'ட' },
    .{ .code = 41, .plain = '\u{0BCA}', .shifted = 'ஒ' },
    .{ .code = 43, .plain = '\\', .shifted = '|' },
    .{ .code = 44, .plain = '\u{0BC6}', .shifted = 'எ' },
    .{ .code = 45, .plain = '\u{0B82}', .shifted = '\u{0B82}' },
    .{ .code = 46, .plain = 'ம', .shifted = 'ண' },
    .{ .code = 47, .plain = 'ந', .shifted = 'ன' },
    .{ .code = 48, .plain = 'வ', .shifted = 'ழ' },
    .{ .code = 49, .plain = 'ல', .shifted = 'ள' },
    .{ .code = 50, .plain = 'ஸ', .shifted = 'ஶ' },
    .{ .code = 51, .plain = ',', .shifted = 'ஷ' },
    .{ .code = 52, .plain = '.', .shifted = '।' },
    .{ .code = 53, .plain = 'ய', .shifted = '?' },
    .{ .code = 57, .plain = ' ', .shifted = ' ', .altgr = '\u{200C}', .altgr_shifted = '\u{200D}' },
    .{ .code = 86, .plain = '<', .shifted = '>' },
};

const guru_keys = [_]Key{
    .{ .code = 2, .plain = '1', .shifted = '!', .altgr = '੧' },
    .{ .code = 3, .plain = '2', .shifted = '@', .altgr = '੨' },
    .{ .code = 4, .plain = '3', .shifted = '\u{0A71}', .altgr = '੩' },
    .{ .code = 5, .plain = '4', .shifted = 'ੴ', .altgr = '੪' },
    .{ .code = 6, .plain = '5', .shifted = '%', .altgr = '੫' },
    .{ .code = 7, .plain = '6', .shifted = '^', .altgr = '੬' },
    .{ .code = 8, .plain = '7', .shifted = '&', .altgr = '੭' },
    .{ .code = 9, .plain = '8', .shifted = '*', .altgr = '੮' },
    .{ .code = 10, .plain = '9', .shifted = '(', .altgr = '੯' },
    .{ .code = 11, .plain = '0', .shifted = ')', .altgr = '੦' },
    .{ .code = 12, .plain = '-', .shifted = '\u{0A03}' },
    .{ .code = 13, .plain = '=', .shifted = '+' },
    .{ .code = 16, .plain = '\u{0A4C}', .shifted = 'ਔ' },
    .{ .code = 17, .plain = '\u{0A48}', .shifted = 'ਐ' },
    .{ .code = 18, .plain = '\u{0A3E}', .shifted = 'ਆ' },
    .{ .code = 19, .plain = '\u{0A40}', .shifted = 'ਈ' },
    .{ .code = 20, .plain = '\u{0A42}', .shifted = 'ਊ' },
    .{ .code = 21, .plain = 'ਬ', .shifted = 'ਭ' },
    .{ .code = 22, .plain = 'ਹ', .shifted = 'ਙ' },
    .{ .code = 23, .plain = 'ਗ', .shifted = 'ਘ' },
    .{ .code = 24, .plain = 'ਦ', .shifted = 'ਧ' },
    .{ .code = 25, .plain = 'ਜ', .shifted = 'ਝ' },
    .{ .code = 26, .plain = 'ਡ', .shifted = 'ਢ' },
    .{ .code = 27, .plain = '\u{0A3C}', .shifted = 'ਞ' },
    .{ .code = 30, .plain = '\u{0A4B}', .shifted = 'ਓ' },
    .{ .code = 31, .plain = '\u{0A47}', .shifted = 'ਏ' },
    .{ .code = 32, .plain = '\u{0A4D}', .shifted = 'ਅ' },
    .{ .code = 33, .plain = '\u{0A3F}', .shifted = 'ਇ' },
    .{ .code = 34, .plain = '\u{0A41}', .shifted = 'ਉ' },
    .{ .code = 35, .plain = 'ਪ', .shifted = 'ਫ' },
    .{ .code = 36, .plain = 'ਰ', .shifted = 'ੜ' },
    .{ .code = 37, .plain = 'ਕ', .shifted = 'ਖ' },
    .{ .code = 38, .plain = 'ਤ', .shifted = 'ਥ' },
    .{ .code = 39, .plain = 'ਚ', .shifted = 'ਛ' },
    .{ .code = 40, .plain = 'ਟ', .shifted = 'ਠ' },
    .{ .code = 41, .plain = '`', .shifted = '~' },
    .{ .code = 43, .plain = '\\', .shifted = '|' },
    .{ .code = 44, .plain = 'z', .shifted = '\u{0A01}' },
    .{ .code = 45, .plain = '\u{0A02}', .shifted = '\u{0A70}', .altgr = '\u{0A71}' },
    .{ .code = 46, .plain = 'ਮ', .shifted = 'ਣ' },
    .{ .code = 47, .plain = 'ਨ', .shifted = 'ਨ' },
    .{ .code = 48, .plain = 'ਵ', .shifted = 'ਵ' },
    .{ .code = 49, .plain = 'ਲ', .shifted = 'ਲ਼' },
    .{ .code = 50, .plain = 'ਸ', .shifted = 'ਸ਼' },
    .{ .code = 51, .plain = ',', .shifted = '<' },
    .{ .code = 52, .plain = '.', .shifted = '।' },
    .{ .code = 53, .plain = 'ਯ', .shifted = '?' },
    .{ .code = 57, .plain = ' ', .shifted = ' ', .altgr = '\u{200C}', .altgr_shifted = '\u{200D}' },
    .{ .code = 86, .plain = '<', .shifted = '>' },
};

const gujr_keys = [_]Key{
    .{ .code = 2, .plain = '1', .shifted = 'ઍ', .altgr = '૧' },
    .{ .code = 3, .plain = '2', .shifted = '\u{0AC5}', .altgr = '૨' },
    .{ .code = 4, .plain = '3', .shifted = '#', .altgr = '૩' },
    .{ .code = 5, .plain = '4', .shifted = '$', .altgr = '૪' },
    .{ .code = 6, .plain = '5', .shifted = '%', .altgr = '૫' },
    .{ .code = 7, .plain = '6', .shifted = '^', .altgr = '૬' },
    .{ .code = 8, .plain = '7', .shifted = '&', .altgr = '૭' },
    .{ .code = 9, .plain = '8', .shifted = '*', .altgr = '૮' },
    .{ .code = 10, .plain = '9', .shifted = '(', .altgr = '૯' },
    .{ .code = 11, .plain = '0', .shifted = ')', .altgr = '૦' },
    .{ .code = 12, .plain = '-', .shifted = '\u{0A83}' },
    .{ .code = 13, .plain = 'ઋ', .shifted = '\u{0AC3}' },
    .{ .code = 16, .plain = '\u{0ACC}', .shifted = 'ઔ' },
    .{ .code = 17, .plain = '\u{0AC8}', .shifted = 'ઐ' },
    .{ .code = 18, .plain = '\u{0ABE}', .shifted = 'આ' },
    .{ .code = 19, .plain = '\u{0AC0}', .shifted = 'ઈ' },
    .{ .code = 20, .plain = '\u{0AC2}', .shifted = 'ઊ' },
    .{ .code = 21, .plain = 'બ', .shifted = 'ભ' },
    .{ .code = 22, .plain = 'હ', .shifted = 'ઙ' },
    .{ .code = 23, .plain = 'ગ', .shifted = 'ઘ' },
    .{ .code = 24, .plain = 'દ', .shifted = 'ધ' },
    .{ .code = 25, .plain = 'જ', .shifted = 'ઝ' },
    .{ .code = 26, .plain = 'ડ', .shifted = 'ઢ' },
    .{ .code = 27, .plain = '\u{0ABC}', .shifted = 'ઞ' },
    .{ .code = 30, .plain = '\u{0ACB}', .shifted = 'ઓ' },
    .{ .code = 31, .plain = '\u{0AC7}', .shifted = 'એ' },
    .{ .code = 32, .plain = '\u{0ACD}', .shifted = 'અ' },
    .{ .code = 33, .plain = '\u{0ABF}', .shifted = 'ઇ' },
    .{ .code = 34, .plain = '\u{0AC1}', .shifted = 'ઉ' },
    .{ .code = 35, .plain = 'પ', .shifted = 'ફ' },
    .{ .code = 36, .plain = 'ર', .shifted = 'ર' },
    .{ .code = 37, .plain = 'ક', .shifted = 'ખ' },
    .{ .code = 38, .plain = 'ત', .shifted = 'થ' },
    .{ .code = 39, .plain = 'ચ', .shifted = 'છ' },
    .{ .code = 40, .plain = 'ટ', .shifted = 'ઠ' },
    .{ .code = 41, .plain = '`', .shifted = '~' },
    .{ .code = 43, .plain = '\u{0AC9}', .shifted = 'ઑ' },
    .{ .code = 44, .plain = 'z', .shifted = 'Z' },
    .{ .code = 45, .plain = '\u{0A82}', .shifted = '\u{0A81}' },
    .{ .code = 46, .plain = 'મ', .shifted = 'ણ' },
    .{ .code = 47, .plain = 'ન', .shifted = 'ન' },
    .{ .code = 48, .plain = 'વ', .shifted = 'વ' },
    .{ .code = 49, .plain = 'લ', .shifted = 'ળ' },
    .{ .code = 50, .plain = 'સ', .shifted = 'શ' },
    .{ .code = 51, .plain = ',', .shifted = 'ષ' },
    .{ .code = 52, .plain = '.', .shifted = '।' },
    .{ .code = 53, .plain = 'ય', .shifted = '?' },
    .{ .code = 57, .plain = ' ', .shifted = ' ', .altgr = '\u{200C}', .altgr_shifted = '\u{200D}' },
    .{ .code = 86, .plain = '<', .shifted = '>' },
};

const thai_keys = [_]Key{
    .{ .code = 2, .plain = 'ๅ', .shifted = '+' },
    .{ .code = 3, .plain = '/', .shifted = '๑' },
    .{ .code = 4, .plain = '-', .shifted = '๒' },
    .{ .code = 5, .plain = 'ภ', .shifted = '๓' },
    .{ .code = 6, .plain = 'ถ', .shifted = '๔' },
    .{ .code = 7, .plain = '\u{0E38}', .shifted = '\u{0E39}' },
    .{ .code = 8, .plain = '\u{0E36}', .shifted = '฿' },
    .{ .code = 9, .plain = 'ค', .shifted = '๕' },
    .{ .code = 10, .plain = 'ต', .shifted = '๖' },
    .{ .code = 11, .plain = 'จ', .shifted = '๗' },
    .{ .code = 12, .plain = 'ข', .shifted = '๘' },
    .{ .code = 13, .plain = 'ช', .shifted = '๙' },
    .{ .code = 16, .plain = 'ๆ', .shifted = '๐' },
    .{ .code = 17, .plain = 'ไ', .shifted = '"' },
    .{ .code = 18, .plain = 'ำ', .shifted = 'ฎ' },
    .{ .code = 19, .plain = 'พ', .shifted = 'ฑ' },
    .{ .code = 20, .plain = 'ะ', .shifted = 'ธ' },
    .{ .code = 21, .plain = '\u{0E31}', .shifted = '\u{0E4D}' },
    .{ .code = 22, .plain = '\u{0E35}', .shifted = '\u{0E4A}' },
    .{ .code = 23, .plain = 'ร', .shifted = 'ณ' },
    .{ .code = 24, .plain = 'น', .shifted = 'ฯ' },
    .{ .code = 25, .plain = 'ย', .shifted = 'ญ' },
    .{ .code = 26, .plain = 'บ', .shifted = 'ฐ' },
    .{ .code = 27, .plain = 'ล', .shifted = ',' },
    .{ .code = 30, .plain = 'ฟ', .shifted = 'ฤ' },
    .{ .code = 31, .plain = 'ห', .shifted = 'ฆ' },
    .{ .code = 32, .plain = 'ก', .shifted = 'ฏ' },
    .{ .code = 33, .plain = 'ด', .shifted = 'โ' },
    .{ .code = 34, .plain = 'เ', .shifted = 'ฌ' },
    .{ .code = 35, .plain = '\u{0E49}', .shifted = '\u{0E47}' },
    .{ .code = 36, .plain = '\u{0E48}', .shifted = '\u{0E4B}' },
    .{ .code = 37, .plain = 'า', .shifted = 'ษ' },
    .{ .code = 38, .plain = 'ส', .shifted = 'ศ' },
    .{ .code = 39, .plain = 'ว', .shifted = 'ซ' },
    .{ .code = 40, .plain = 'ง', .shifted = '.' },
    .{ .code = 41, .plain = '_', .shifted = '%' },
    .{ .code = 43, .plain = 'ฃ', .shifted = 'ฅ' },
    .{ .code = 44, .plain = 'ผ', .shifted = '(' },
    .{ .code = 45, .plain = 'ป', .shifted = ')' },
    .{ .code = 46, .plain = 'แ', .shifted = 'ฉ' },
    .{ .code = 47, .plain = 'อ', .shifted = 'ฮ' },
    .{ .code = 48, .plain = '\u{0E34}', .shifted = '\u{0E3A}' },
    .{ .code = 49, .plain = '\u{0E37}', .shifted = '\u{0E4C}' },
    .{ .code = 50, .plain = 'ท', .shifted = '?' },
    .{ .code = 51, .plain = 'ม', .shifted = 'ฒ' },
    .{ .code = 52, .plain = 'ใ', .shifted = 'ฬ' },
    .{ .code = 53, .plain = 'ฝ', .shifted = 'ฦ' },
    .{ .code = 57, .plain = ' ', .shifted = ' ', .altgr = '\u{200B}' },
    .{ .code = 86, .plain = '<', .shifted = '>' },
};

const knda_keys = [_]Key{
    .{ .code = 2, .plain = '1', .shifted = '!', .altgr = '೧' },
    .{ .code = 3, .plain = '2', .shifted = '@', .altgr = '೨' },
    .{ .code = 4, .plain = '3', .shifted = '#', .altgr = '೩' },
    .{ .code = 5, .plain = '4', .shifted = '$', .altgr = '೪' },
    .{ .code = 6, .plain = '5', .shifted = '%', .altgr = '೫' },
    .{ .code = 7, .plain = '6', .shifted = '^', .altgr = '೬' },
    .{ .code = 8, .plain = '7', .shifted = '&', .altgr = '೭' },
    .{ .code = 9, .plain = '8', .shifted = '*', .altgr = '೮' },
    .{ .code = 10, .plain = '9', .shifted = '(', .altgr = '೯' },
    .{ .code = 11, .plain = '0', .shifted = ')', .altgr = '೦' },
    .{ .code = 12, .plain = '-', .shifted = '\u{0C83}' },
    .{ .code = 13, .plain = '\u{0CC3}', .shifted = 'ಋ' },
    .{ .code = 16, .plain = '\u{0CCC}', .shifted = 'ಔ' },
    .{ .code = 17, .plain = '\u{0CC8}', .shifted = 'ಐ' },
    .{ .code = 18, .plain = '\u{0CBE}', .shifted = 'ಆ' },
    .{ .code = 19, .plain = '\u{0CC0}', .shifted = 'ಈ' },
    .{ .code = 20, .plain = '\u{0CC2}', .shifted = 'ಊ' },
    .{ .code = 21, .plain = 'ಬ', .shifted = 'ಭ' },
    .{ .code = 22, .plain = 'ಹ', .shifted = 'ಙ' },
    .{ .code = 23, .plain = 'ಗ', .shifted = 'ಘ' },
    .{ .code = 24, .plain = 'ದ', .shifted = 'ಧ' },
    .{ .code = 25, .plain = 'ಜ', .shifted = 'ಝ' },
    .{ .code = 26, .plain = 'ಡ', .shifted = 'ಢ' },
    .{ .code = 27, .plain = '\u{0CBC}', .shifted = 'ಞ' },
    .{ .code = 30, .plain = '\u{0CCB}', .shifted = 'ಓ' },
    .{ .code = 31, .plain = '\u{0CC7}', .shifted = 'ಏ' },
    .{ .code = 32, .plain = '\u{0CCD}', .shifted = 'ಅ' },
    .{ .code = 33, .plain = '\u{0CBF}', .shifted = 'ಇ' },
    .{ .code = 34, .plain = '\u{0CC1}', .shifted = 'ಉ' },
    .{ .code = 35, .plain = 'ಪ', .shifted = 'ಫ' },
    .{ .code = 36, .plain = 'ರ', .shifted = 'ಱ' },
    .{ .code = 37, .plain = 'ಕ', .shifted = 'ಖ' },
    .{ .code = 38, .plain = 'ತ', .shifted = 'ಥ' },
    .{ .code = 39, .plain = 'ಚ', .shifted = 'ಛ' },
    .{ .code = 40, .plain = 'ಟ', .shifted = 'ಠ' },
    .{ .code = 41, .plain = '\u{0CCA}', .shifted = 'ಒ' },
    .{ .code = 43, .plain = '\\', .shifted = '|' },
    .{ .code = 44, .plain = '\u{0CC6}', .shifted = 'ಎ' },
    .{ .code = 45, .plain = '\u{0C82}', .shifted = '\u{0C82}' },
    .{ .code = 46, .plain = 'ಮ', .shifted = 'ಣ' },
    .{ .code = 47, .plain = 'ನ', .shifted = 'ನ' },
    .{ .code = 48, .plain = 'ವ', .shifted = '\u{0CB4}' },
    .{ .code = 49, .plain = 'ಲ', .shifted = 'ಳ' },
    .{ .code = 50, .plain = 'ಸ', .shifted = 'ಶ' },
    .{ .code = 51, .plain = ',', .shifted = 'ಷ' },
    .{ .code = 52, .plain = '.', .shifted = '>' },
    .{ .code = 53, .plain = 'ಯ', .shifted = '@' },
    .{ .code = 57, .plain = ' ', .shifted = ' ', .altgr = '\u{200C}', .altgr_shifted = '\u{200D}' },
    .{ .code = 86, .plain = '<', .shifted = '>' },
};

const mlym_keys = [_]Key{
    .{ .code = 2, .plain = '1', .shifted = '!', .altgr = '൧' },
    .{ .code = 3, .plain = '2', .shifted = '@', .altgr = '൨' },
    .{ .code = 4, .plain = '3', .shifted = '#', .altgr = '൩' },
    .{ .code = 5, .plain = '4', .shifted = '$', .altgr = '൪' },
    .{ .code = 6, .plain = '5', .shifted = '%', .altgr = '൫' },
    .{ .code = 7, .plain = '6', .shifted = '^', .altgr = '൬' },
    .{ .code = 8, .plain = '7', .shifted = '&', .altgr = '൭' },
    .{ .code = 9, .plain = '8', .shifted = '*', .altgr = '൮' },
    .{ .code = 10, .plain = '9', .shifted = '(', .altgr = '൯' },
    .{ .code = 11, .plain = '0', .shifted = ')', .altgr = '൦' },
    .{ .code = 12, .plain = '-', .shifted = '\u{0D03}' },
    .{ .code = 13, .plain = '\u{0D43}', .shifted = 'ഋ' },
    .{ .code = 16, .plain = '\u{0D4C}', .shifted = 'ഔ' },
    .{ .code = 17, .plain = '\u{0D48}', .shifted = 'ഐ' },
    .{ .code = 18, .plain = '\u{0D3E}', .shifted = 'ആ' },
    .{ .code = 19, .plain = '\u{0D40}', .shifted = 'ഈ' },
    .{ .code = 20, .plain = '\u{0D42}', .shifted = 'ഊ' },
    .{ .code = 21, .plain = 'ബ', .shifted = 'ഭ' },
    .{ .code = 22, .plain = 'ഹ', .shifted = 'ങ' },
    .{ .code = 23, .plain = 'ഗ', .shifted = 'ഘ' },
    .{ .code = 24, .plain = 'ദ', .shifted = 'ധ' },
    .{ .code = 25, .plain = 'ജ', .shifted = 'ഝ' },
    .{ .code = 26, .plain = 'ഡ', .shifted = 'ഢ' },
    .{ .code = 27, .plain = '\u{200D}', .shifted = 'ഞ' },
    .{ .code = 30, .plain = '\u{0D4B}', .shifted = 'ഓ' },
    .{ .code = 31, .plain = '\u{0D47}', .shifted = 'ഏ' },
    .{ .code = 32, .plain = '\u{0D4D}', .shifted = 'അ' },
    .{ .code = 33, .plain = '\u{0D3F}', .shifted = 'ഇ' },
    .{ .code = 34, .plain = '\u{0D41}', .shifted = 'ഉ' },
    .{ .code = 35, .plain = 'പ', .shifted = 'ഫ' },
    .{ .code = 36, .plain = 'ര', .shifted = 'റ' },
    .{ .code = 37, .plain = 'ക', .shifted = 'ഖ' },
    .{ .code = 38, .plain = 'ത', .shifted = 'ഥ' },
    .{ .code = 39, .plain = 'ച', .shifted = 'ഛ' },
    .{ .code = 40, .plain = 'ട', .shifted = 'ഠ' },
    .{ .code = 41, .plain = '\u{0D4A}', .shifted = 'ഒ' },
    .{ .code = 43, .plain = '\u{200C}', .shifted = '\\' },
    .{ .code = 44, .plain = '\u{0D46}', .shifted = 'എ' },
    .{ .code = 45, .plain = '\u{0D02}', .shifted = '\u{200B}' },
    .{ .code = 46, .plain = 'മ', .shifted = 'ണ' },
    .{ .code = 47, .plain = 'ന', .shifted = 'ന' },
    .{ .code = 48, .plain = 'വ', .shifted = 'ഴ' },
    .{ .code = 49, .plain = 'ല', .shifted = 'ള' },
    .{ .code = 50, .plain = 'സ', .shifted = 'ശ' },
    .{ .code = 51, .plain = ',', .shifted = 'ഷ' },
    .{ .code = 52, .plain = '.', .shifted = '\u{200D}' },
    .{ .code = 53, .plain = 'യ', .shifted = '?' },
    .{ .code = 57, .plain = ' ', .shifted = ' ', .altgr = '\u{200C}', .altgr_shifted = '\u{200D}' },
    .{ .code = 86, .plain = '<', .shifted = '>' },
};

const orya_keys = [_]Key{
    .{ .code = 2, .plain = '1', .shifted = '!', .altgr = '୧' },
    .{ .code = 3, .plain = '2', .shifted = '@', .altgr = '୨' },
    .{ .code = 4, .plain = '3', .shifted = '#', .altgr = '୩' },
    .{ .code = 5, .plain = '4', .shifted = '$', .altgr = '୪' },
    .{ .code = 6, .plain = '5', .shifted = '%', .altgr = '୫' },
    .{ .code = 7, .plain = '6', .shifted = '^', .altgr = '୬' },
    .{ .code = 8, .plain = '7', .shifted = '&', .altgr = '୭' },
    .{ .code = 9, .plain = '8', .shifted = '*', .altgr = '୮' },
    .{ .code = 10, .plain = '9', .shifted = '(', .altgr = '୯' },
    .{ .code = 11, .plain = '0', .shifted = ')', .altgr = '୦' },
    .{ .code = 12, .plain = '-', .shifted = '\u{0B03}' },
    .{ .code = 13, .plain = '\u{0B43}', .shifted = 'ଋ' },
    .{ .code = 16, .plain = '\u{0B4C}', .shifted = 'ଔ' },
    .{ .code = 17, .plain = '\u{0B48}', .shifted = 'ଐ' },
    .{ .code = 18, .plain = '\u{0B3E}', .shifted = 'ଆ' },
    .{ .code = 19, .plain = '\u{0B40}', .shifted = 'ଈ' },
    .{ .code = 20, .plain = '\u{0B42}', .shifted = 'ଊ' },
    .{ .code = 21, .plain = 'ବ', .shifted = 'ଭ' },
    .{ .code = 22, .plain = 'ହ', .shifted = 'ଙ' },
    .{ .code = 23, .plain = 'ଗ', .shifted = 'ଘ' },
    .{ .code = 24, .plain = 'ଦ', .shifted = 'ଧ' },
    .{ .code = 25, .plain = 'ଜ', .shifted = 'ଝ' },
    .{ .code = 26, .plain = 'ଡ', .shifted = 'ଢ' },
    .{ .code = 27, .plain = '\u{0B3C}', .shifted = 'ଞ' },
    .{ .code = 30, .plain = '\u{0B4B}', .shifted = 'ଓ' },
    .{ .code = 31, .plain = '\u{0B47}', .shifted = 'ଏ' },
    .{ .code = 32, .plain = '\u{0B4D}', .shifted = 'ଅ' },
    .{ .code = 33, .plain = '\u{0B3F}', .shifted = 'ଇ' },
    .{ .code = 34, .plain = '\u{0B41}', .shifted = 'ଉ' },
    .{ .code = 35, .plain = 'ପ', .shifted = 'ଫ' },
    .{ .code = 36, .plain = 'ର', .shifted = 'ର' },
    .{ .code = 37, .plain = 'କ', .shifted = 'ଖ' },
    .{ .code = 38, .plain = 'ତ', .shifted = 'ଥ' },
    .{ .code = 39, .plain = 'ଚ', .shifted = 'ଛ' },
    .{ .code = 40, .plain = 'ଟ', .shifted = 'ଠ' },
    .{ .code = 41, .plain = '`', .shifted = '~' },
    .{ .code = 43, .plain = '\\', .shifted = '|' },
    .{ .code = 44, .plain = 'z', .shifted = 'Z' },
    .{ .code = 45, .plain = '\u{0B02}', .shifted = '\u{0B01}' },
    .{ .code = 46, .plain = 'ମ', .shifted = 'ଣ' },
    .{ .code = 47, .plain = 'ନ', .shifted = 'ନ' },
    .{ .code = 48, .plain = 'ଵ', .shifted = 'ଵ' },
    .{ .code = 49, .plain = 'ଲ', .shifted = 'ଳ' },
    .{ .code = 50, .plain = 'ସ', .shifted = 'ଶ' },
    .{ .code = 51, .plain = ',', .shifted = 'ଷ' },
    .{ .code = 52, .plain = '.', .shifted = '>' },
    .{ .code = 53, .plain = 'ଯ', .shifted = '@' },
    .{ .code = 57, .plain = ' ', .shifted = ' ', .altgr = '\u{200C}', .altgr_shifted = '\u{200D}' },
    .{ .code = 86, .plain = '<', .shifted = '>' },
};

const ur_keys = [_]Key{
    .{ .code = 2, .plain = '1', .shifted = '!' },
    .{ .code = 3, .plain = '2', .shifted = '@' },
    .{ .code = 4, .plain = '3', .shifted = '#' },
    .{ .code = 5, .plain = '4', .shifted = '$' },
    .{ .code = 6, .plain = '5', .shifted = '%' },
    .{ .code = 7, .plain = '6', .shifted = '^' },
    .{ .code = 8, .plain = '7', .shifted = '&' },
    .{ .code = 9, .plain = '8', .shifted = '*' },
    .{ .code = 10, .plain = '9', .shifted = ')' },
    .{ .code = 11, .plain = '0', .shifted = '(' },
    .{ .code = 12, .plain = '-', .shifted = '_' },
    .{ .code = 13, .plain = '=', .shifted = '+' },
    .{ .code = 16, .plain = 'ق', .shifted = '\u{0652}', .altgr = '\u{200D}' },
    .{ .code = 17, .plain = 'و', .shifted = 'ؤ', .altgr = '\u{200C}' },
    .{ .code = 18, .plain = 'ع', .shifted = '\u{0670}' },
    .{ .code = 19, .plain = 'ر', .shifted = 'ڑ' },
    .{ .code = 20, .plain = 'ت', .shifted = 'ٹ' },
    .{ .code = 21, .plain = 'ے', .shifted = '\u{064E}' },
    .{ .code = 22, .plain = 'ء', .shifted = 'ئ' },
    .{ .code = 23, .plain = 'ی', .shifted = '\u{0650}' },
    .{ .code = 24, .plain = 'ہ', .shifted = 'ۃ' },
    .{ .code = 25, .plain = 'پ', .shifted = '\u{064F}' },
    .{ .code = 26, .plain = ']', .shifted = '}' },
    .{ .code = 27, .plain = '[', .shifted = '{' },
    .{ .code = 30, .plain = 'ا', .shifted = 'آ' },
    .{ .code = 31, .plain = 'س', .shifted = 'ص' },
    .{ .code = 32, .plain = 'د', .shifted = 'ڈ' },
    .{ .code = 33, .plain = 'ف', .shifted = '\u{0651}' },
    .{ .code = 34, .plain = 'گ', .shifted = 'غ' },
    .{ .code = 35, .plain = 'ح', .shifted = 'ھ' },
    .{ .code = 36, .plain = 'ج', .shifted = 'ض' },
    .{ .code = 37, .plain = 'ک', .shifted = 'خ' },
    .{ .code = 38, .plain = 'ل', .shifted = '\u{0654}' },
    .{ .code = 39, .plain = '؛', .shifted = ':' },
    .{ .code = 40, .plain = '\'', .shifted = '"' },
    .{ .code = 41, .plain = '\u{064B}', .shifted = '~', .altgr = '\u{200C}' },
    .{ .code = 43, .plain = '\\', .shifted = '|' },
    .{ .code = 44, .plain = 'ز', .shifted = 'ذ' },
    .{ .code = 45, .plain = 'ش', .shifted = 'ژ' },
    .{ .code = 46, .plain = 'چ', .shifted = 'ث' },
    .{ .code = 47, .plain = 'ط', .shifted = 'ظ' },
    .{ .code = 48, .plain = 'ب', .shifted = '.' },
    .{ .code = 49, .plain = 'ن', .shifted = 'ں' },
    .{ .code = 50, .plain = 'م', .shifted = '\u{0658}' },
    .{ .code = 51, .plain = '،', .shifted = '<' },
    .{ .code = 52, .plain = '۔', .shifted = '>' },
    .{ .code = 53, .plain = '/', .shifted = '؟' },
    .{ .code = 86, .plain = '|', .shifted = '¦' },
    .{ .code = 57, .plain = ' ', .shifted = ' ' },
};

/// Korean's 2-set (Dubeolsik) keyboard: Hangul's letters on the US one's
/// letter keys, with Shift the doubled consonants and ㅒ and ㅖ.
const ko_keys = blk: {
    @setEvalBranchQuota(20_000);
    var keys = us_keys;
    const letters = "ㅂㅈㄷㄱㅅㅛㅕㅑㅐㅔㅁㄴㅇㄹㅎㅗㅓㅏㅣㅋㅌㅊㅍㅠㅜㅡ";
    const shifted = "ㅃㅉㄸㄲㅆㅛㅕㅑㅒㅖㅁㄴㅇㄹㅎㅗㅓㅏㅣㅋㅌㅊㅍㅠㅜㅡ";
    const qwerty = "qwertyuiopasdfghjklzxcvbnm";
    const plain = codepoints(letters);
    const shift = codepoints(shifted);
    for (&keys) |*k| if (std.mem.indexOfScalar(u8, qwerty, std.math.cast(u8, k.plain) orelse 0)) |i| {
        k.plain = plain[i];
        k.shifted = shift[i];
    };
    break :blk keys;
};

/// The Russian keyboard (ЙЦУКЕН).
const ru_keys = blk: {
    @setEvalBranchQuota(10_000);
    break :blk row(2, "1234567890-=", "!\"№;%:?*()_+") ++
        row(16, "йцукенгшщзхъ", "ЙЦУКЕНГШЩЗХЪ") ++
        row(30, "фывапролджэё", "ФЫВАПРОЛДЖЭЁ") ++
        [_]Key{.{ .code = 43, .plain = '\\', .shifted = '/' }} ++
        row(44, "ячсмитьбю.", "ЯЧСМИТЬБЮ,") ++
        [_]Key{
            .{ .code = 57, .plain = ' ', .shifted = ' ' },
            .{ .code = 86, .plain = '\\', .shifted = '/' },
        };
};

/// The Ukrainian keyboard: Russian's with і for ы, ї for ъ, є for э, ґ
/// beside Enter and the apostrophe for ё; AltGr and г, ґ too.
const ua_keys = blk: {
    @setEvalBranchQuota(10_000);
    var keys = row(2, "1234567890-=", "!\"№;%:?*()_+") ++
        row(16, "йцукенгшщзхї", "ЙЦУКЕНГШЩЗХЇ") ++
        row(30, "фівапролджє'", "ФІВАПРОЛДЖЄʼ") ++
        [_]Key{.{ .code = 43, .plain = 'ґ', .shifted = 'Ґ', .altgr = '\\', .altgr_shifted = '|' }} ++
        row(44, "ячсмитьбю.", "ЯЧСМИТЬБЮ,") ++
        [_]Key{
            .{ .code = 57, .plain = ' ', .shifted = ' ' },
            .{ .code = 86, .plain = '\\', .shifted = '/' },
        };
    for (&keys) |*k| if (k.code == 22) {
        k.altgr = 'ґ';
        k.altgr_shifted = 'Ґ';
    };
    break :blk keys;
};

/// Turkish Q: ı and İ (its i's capital), ğ ü ş ö ç, and on AltGr @ € and
/// the brackets.
const tr_keys = blk: {
    @setEvalBranchQuota(10_000);
    var keys = row(2, "1234567890*-", "!'^+%&/()=?_") ++
        row(16, "qwertyuıopğü", "QWERTYUIOPĞÜ") ++
        row(30, "asdfghjklşi\"", "ASDFGHJKLŞİé") ++
        [_]Key{.{ .code = 43, .plain = ',', .shifted = ';' }} ++
        row(44, "zxcvbnmöç.", "ZXCVBNMÖÇ:") ++
        [_]Key{
            .{ .code = 57, .plain = ' ', .shifted = ' ' },
            .{ .code = 86, .plain = '<', .shifted = '>' },
        };
    for (&keys) |*k| k.altgr = switch (k.code) {
        16 => '@',
        18 => '€',
        3 => '£',
        4 => '#',
        5 => '$',
        8 => '{',
        9 => '[',
        10 => ']',
        11 => '}',
        12 => '\\',
        13 => '|',
        26 => '¨',
        27 => '~',
        39 => '´',
        else => null,
    };
    break :blk keys;
};

/// Vietnamese: ă â ê ô and đ on the digits' keys (AltGr, the digits), the
/// tones (huyền, hỏi, ngã, sắc, nặng) as dead keys on 5 to 9, ư and ơ
/// after P.
const vn_keys = blk: {
    @setEvalBranchQuota(10_000);
    var keys = us_keys;
    for (&keys) |*k| {
        const vn: ?[2]u21 = switch (k.code) {
            2 => .{ 'ă', 'Ă' },
            3 => .{ 'â', 'Â' },
            4 => .{ 'ê', 'Ê' },
            5 => .{ 'ô', 'Ô' },
            6 => .{ dead_grave, '%' },
            7 => .{ dead_hook, '^' },
            8 => .{ dead_tilde, '&' },
            9 => .{ dead_acute, '*' },
            10 => .{ dead_belowdot, '(' },
            11 => .{ 'đ', 'Đ' },
            13 => .{ '₫', '+' },
            26 => .{ 'ư', 'Ư' },
            27 => .{ 'ơ', 'Ơ' },
            else => null,
        };
        if (vn) |v| {
            // the digits on AltGr
            if (k.code >= 2 and k.code <= 11) k.altgr = k.plain;
            k.plain = v[0];
            k.shifted = v[1];
        }
    }
    break :blk keys;
};

/// Italian: è é ò ç à ° ù § ì, and on AltGr [ ] @ # and €.
const it_keys = blk: {
    @setEvalBranchQuota(10_000);
    var keys = row(2, "1234567890'ì", "!\"£$%&/()=?^") ++
        row(16, "qwertyuiopè+", "QWERTYUIOPé*") ++
        row(30, "asdfghjklòà\\", "ASDFGHJKLç°|") ++
        [_]Key{.{ .code = 43, .plain = 'ù', .shifted = '§' }} ++
        row(44, "zxcvbnm,.-", "ZXCVBNM;:_") ++
        [_]Key{
            .{ .code = 57, .plain = ' ', .shifted = ' ' },
            .{ .code = 86, .plain = '<', .shifted = '>' },
        };
    for (&keys) |*k| k.altgr = switch (k.code) {
        18 => '€',
        26 => '[',
        27 => ']',
        39 => '@',
        40 => '#',
        else => null,
    };
    break :blk keys;
};

/// Polish programmer's: the US keyboard, AltGr and a letter typing ą ć ę
/// ł ń ó ś ź ż (ź on X, as XKB has it), AltGr and 5 the euro.
const pl_keys = blk: {
    var keys = us_keys;
    for (&keys) |*k| {
        const pl: ?[2]u21 = switch (k.code) {
            30 => .{ 'ą', 'Ą' },
            46 => .{ 'ć', 'Ć' },
            18 => .{ 'ę', 'Ę' },
            38 => .{ 'ł', 'Ł' },
            49 => .{ 'ń', 'Ń' },
            24 => .{ 'ó', 'Ó' },
            31 => .{ 'ś', 'Ś' },
            45 => .{ 'ź', 'Ź' },
            44 => .{ 'ż', 'Ż' },
            else => null,
        };
        if (pl) |l| {
            k.altgr = l[0];
            k.altgr_shifted = l[1];
        }
        if (k.code == 6) k.altgr = '€';
    }
    break :blk keys;
};

/// Romanian standard: ă î â ș ț on the US keyboard's [ ] \ ; ' keys (AltGr
/// typing what the US keyboard has there), „ and ” on the key before 1,
/// and on AltGr € § ß đ ł © « ».
const ro_keys = blk: {
    var keys = us_keys;
    for (&keys) |*k| {
        const ro: ?[4]u21 = switch (k.code) {
            41 => .{ '„', '”', '`', '~' },
            26 => .{ 'ă', 'Ă', '[', '{' },
            27 => .{ 'î', 'Î', ']', '}' },
            43 => .{ 'â', 'Â', '\\', '|' },
            39 => .{ 'ș', 'Ș', ';', ':' },
            40 => .{ 'ț', 'Ț', '\'', '"' },
            86 => .{ '\\', '|', '\\', '|' },
            else => null,
        };
        if (ro) |r| {
            k.plain = r[0];
            k.shifted = r[1];
            k.altgr = r[2];
            k.altgr_shifted = r[3];
        }
        const altgr: ?[2]u21 = switch (k.code) {
            18 => .{ '€', '€' },
            25 => .{ '§', '§' },
            31 => .{ 'ß', 'ẞ' },
            32 => .{ 'đ', 'Đ' },
            38 => .{ 'ł', 'Ł' },
            46 => .{ '©', '©' },
            51 => .{ '<', '«' },
            52 => .{ '>', '»' },
            else => null,
        };
        if (altgr) |a| {
            k.altgr = a[0];
            k.altgr_shifted = a[1];
        }
    }
    break :blk keys;
};

/// Zhuyin's (Dai-Chien): the US keyboard, its digits, letters and , . / ;
/// - typing Bopomofo (ㄅ on 1, ㄆ on Q, ㄇ on A, ㄈ on Z) and the tone marks
/// (ˇ ˋ ˊ ˙ on 3 4 6 7); Shift with , and . types them (，and 。 in
/// Chinese).
const zhuyin_keys = blk: {
    @setEvalBranchQuota(20_000);
    var keys = us_keys;
    const qwerty = "1234567890-qwertyuiopasdfghjkl;zxcvbnm,./";
    const symbols = codepoints("ㄅㄉˇˋㄓˊ˙ㄚㄞㄢㄦㄆㄊㄍㄐㄔㄗㄧㄛㄟㄣㄇㄋㄎㄑㄕㄘㄨㄜㄠㄤㄈㄌㄏㄒㄖㄙㄩㄝㄡㄥ");
    for (&keys) |*k| if (std.mem.indexOfScalar(u8, qwerty, std.math.cast(u8, k.plain) orelse 0)) |i| {
        switch (k.plain) {
            ',', '.' => k.shifted = k.plain,
            else => {},
        }
        k.plain = symbols[i];
    };
    break :blk keys;
};

/// Nepali's, from XKB's "np": what a key types alone, with Shift, and
/// with AltGr (and both). The digits are Western, AltGr typing Nepali's;
/// AltGr types the US keyboard's punctuation the letters took.
const np_keys = [_]Key{
    .{ .code = 41, .plain = 'ऽ', .shifted = '\u{093C}', .altgr = '`', .altgr_shifted = '~' },
    .{ .code = 2, .plain = '1', .shifted = '!', .altgr = '१' },
    .{ .code = 3, .plain = '2', .shifted = '@', .altgr = '२' },
    .{ .code = 4, .plain = '3', .shifted = '#', .altgr = '३' },
    .{ .code = 5, .plain = '4', .shifted = '$', .altgr = '४' },
    .{ .code = 6, .plain = '5', .shifted = '%', .altgr = '५' },
    .{ .code = 7, .plain = '6', .shifted = '^', .altgr = '६' },
    .{ .code = 8, .plain = '7', .shifted = '&', .altgr = '७' },
    .{ .code = 9, .plain = '8', .shifted = '*', .altgr = '८' },
    .{ .code = 10, .plain = '9', .shifted = '(', .altgr = '९' },
    .{ .code = 11, .plain = '0', .shifted = ')', .altgr = '०' },
    .{ .code = 12, .plain = '-', .shifted = '\u{0952}', .altgr_shifted = '_' },
    .{ .code = 13, .plain = '\u{200D}', .shifted = '\u{200C}', .altgr = '=', .altgr_shifted = '+' },
    .{ .code = 16, .plain = 'ट', .shifted = 'ठ' },
    .{ .code = 17, .plain = '\u{094C}', .shifted = 'औ' },
    .{ .code = 18, .plain = '\u{0947}', .shifted = '\u{0948}' },
    .{ .code = 19, .plain = 'र', .shifted = '\u{0943}' },
    .{ .code = 20, .plain = 'त', .shifted = 'थ' },
    .{ .code = 21, .plain = 'य', .shifted = 'ञ' },
    .{ .code = 22, .plain = '\u{0941}', .shifted = '\u{0942}' },
    .{ .code = 23, .plain = '\u{093F}', .shifted = '\u{0940}' },
    .{ .code = 24, .plain = '\u{094B}', .shifted = 'ओ' },
    .{ .code = 25, .plain = 'प', .shifted = 'फ' },
    .{ .code = 26, .plain = 'इ', .shifted = 'ई', .altgr = '[', .altgr_shifted = '{' },
    .{ .code = 27, .plain = 'ए', .shifted = 'ऐ', .altgr = ']', .altgr_shifted = '}' },
    .{ .code = 30, .plain = '\u{093E}', .shifted = 'आ' },
    .{ .code = 31, .plain = 'स', .shifted = 'श' },
    .{ .code = 32, .plain = 'द', .shifted = 'ध' },
    .{ .code = 33, .plain = 'उ', .shifted = 'ऊ' },
    .{ .code = 34, .plain = 'ग', .shifted = 'घ' },
    .{ .code = 35, .plain = 'ह', .shifted = 'अ' },
    .{ .code = 36, .plain = 'ज', .shifted = 'झ' },
    .{ .code = 37, .plain = 'क', .shifted = 'ख' },
    .{ .code = 38, .plain = 'ल', .shifted = '॥' },
    .{ .code = 39, .plain = ';', .shifted = ':' },
    .{ .code = 40, .plain = '\'', .shifted = '"' },
    .{ .code = 43, .plain = 'ॐ', .shifted = '\u{0903}', .altgr = '\\', .altgr_shifted = '|' },
    .{ .code = 44, .plain = 'ष', .shifted = 'ऋ' },
    .{ .code = 45, .plain = 'ड', .shifted = 'ढ' },
    .{ .code = 46, .plain = 'च', .shifted = 'छ' },
    .{ .code = 47, .plain = 'व', .shifted = '\u{0901}' },
    .{ .code = 48, .plain = 'ब', .shifted = 'भ' },
    .{ .code = 49, .plain = 'न', .shifted = 'ण' },
    .{ .code = 50, .plain = 'म', .shifted = '\u{0902}' },
    .{ .code = 51, .plain = ',', .shifted = 'ङ', .altgr = '<' },
    .{ .code = 52, .plain = '।', .shifted = '.', .altgr = '>' },
    .{ .code = 53, .plain = '\u{094D}', .shifted = '?', .altgr = '/' },
    .{ .code = 57, .plain = ' ', .shifted = ' ' },
    .{ .code = 86, .plain = '<', .shifted = '>' },
};

/// US international with AltGr dead keys: the US keyboard, AltGr typing
/// the accented letters (é on E, ë on R, ï on J ...), and the accents as
/// dead keys on AltGr and ` ' 6.
const us_intl_keys = blk: {
    var keys = us_keys;
    for (&keys) |*k| {
        const intl: ?[2]u21 = switch (k.code) {
            2 => .{ '¹', '¡' },
            3 => .{ '²', '²' },
            4 => .{ '³', '³' },
            5 => .{ '¤', '£' },
            6 => .{ '€', '€' },
            7 => .{ dead_circumflex, '¼' },
            12 => .{ '¥', '¥' },
            13 => .{ '×', '÷' },
            16 => .{ 'ä', 'Ä' },
            17 => .{ 'å', 'Å' },
            18 => .{ 'é', 'É' },
            19 => .{ 'ë', 'Ë' },
            20 => .{ 'þ', 'Þ' },
            21 => .{ 'ü', 'Ü' },
            22 => .{ 'ú', 'Ú' },
            23 => .{ 'í', 'Í' },
            24 => .{ 'ó', 'Ó' },
            25 => .{ 'ö', 'Ö' },
            26 => .{ '«', '“' },
            27 => .{ '»', '”' },
            30 => .{ 'á', 'Á' },
            31 => .{ 'ß', '§' },
            32 => .{ 'ð', 'Ð' },
            36 => .{ 'ï', 'Ï' },
            37 => .{ 'œ', 'Œ' },
            38 => .{ 'ø', 'Ø' },
            39 => .{ '¶', '°' },
            40 => .{ dead_acute, dead_diaeresis },
            41 => .{ dead_grave, dead_tilde },
            44 => .{ 'æ', 'Æ' },
            45 => .{ 'œ', 'Œ' },
            46 => .{ '©', '¢' },
            49 => .{ 'ñ', 'Ñ' },
            50 => .{ 'µ', '±' },
            51 => .{ 'ç', 'Ç' },
            53 => .{ '¿', '¿' },
            else => null,
        };
        if (intl) |i| {
            k.altgr = i[0];
            k.altgr_shifted = i[1];
        }
    }
    break :blk keys;
};

/// Persian (XKB's "ir"): its letters, with Shift the harakat and
/// punctuation; Western digits, AltGr typing Persian's; Shift and the key
/// after D (ذ), a zero-width non-joiner.
const ir_keys = blk: {
    @setEvalBranchQuota(20_000);
    var keys = row(2, "1234567890-=", "!٬٫﷼٪×،*)(ـ+") ++
        row(16, "ضصثقفغعهخحجچ", "\u{652}\u{64C}\u{64D}\u{64B}\u{64F}\u{650}\u{64E}\u{651}][}{") ++
        row(30, "شسیبلاتنمکگ\u{200D}", "ؤئيإأآة»«:؛÷") ++
        [_]Key{.{ .code = 43, .plain = '\\', .shifted = '|' }} ++
        row(44, "ظطزرذدپو./", "ك\u{653}ژ\u{670}\u{200C}\u{654}ء><؟") ++
        [_]Key{
            .{ .code = 57, .plain = ' ', .shifted = ' ' },
            .{ .code = 86, .plain = '<', .shifted = '>' },
        };
    // ۱ to ۹, then ۰
    for (keys[0..10], 0..) |*k, i| k.altgr = if (i == 9) '۰' else @intCast('۱' + i);
    break :blk keys;
};

/// A UK keyboard: the US one with ", £, @, ¬ and # where the UK has them,
/// the extra key beside the left Shift, and the euro on AltGr+4.
const gb_keys = blk: {
    var keys = us_keys;
    for (&keys) |*k| switch (k.code) {
        3 => k.shifted = '"',
        4 => k.shifted = '£',
        5 => k.altgr = '€',
        40 => k.shifted = '@',
        41 => {
            k.shifted = '¬';
            k.altgr = '¦';
        },
        43 => {
            k.plain = '#';
            k.shifted = '~';
        },
        86 => {
            k.plain = '\\';
            k.shifted = '|';
        },
        else => {},
    };
    break :blk keys;
};

/// Spanish (Spain): ñ and ç, ¡ and ¿, and accents as dead keys (` and ^
/// on the key after P, ´ and ¨ on the key after Ñ: then the letter); on
/// AltGr, | @ # ~ € ¬ over the numbers, and € on E.
const es_keys = blk: {
    var keys = row(2, "1234567890'¡", "!\"·$%&/()=?¿") ++
        row(16, "qwertyuiop", "QWERTYUIOP") ++
        [_]Key{
            .{ .code = 26, .plain = dead_grave, .shifted = dead_circumflex, .altgr = '[' },
            .{ .code = 27, .plain = '+', .shifted = '*', .altgr = ']' },
        } ++
        row(30, "asdfghjkl", "ASDFGHJKL") ++
        [_]Key{
            .{ .code = 39, .plain = 'ñ', .shifted = 'Ñ' },
            .{ .code = 40, .plain = dead_acute, .shifted = dead_diaeresis, .altgr = '{' },
            .{ .code = 41, .plain = 'º', .shifted = 'ª', .altgr = '\\' },
            .{ .code = 43, .plain = 'ç', .shifted = 'Ç', .altgr = '}' },
        } ++
        row(44, "zxcvbnm,.-", "ZXCVBNM;:_") ++
        [_]Key{
            .{ .code = 57, .plain = ' ', .shifted = ' ' },
            .{ .code = 86, .plain = '<', .shifted = '>' },
        };
    for (&keys) |*k| k.altgr = switch (k.code) {
        2 => '|',
        3 => '@',
        4 => '#',
        5 => '~',
        6, 18 => '€',
        7 => '¬',
        else => k.altgr,
    };
    break :blk keys;
};

/// Latin American Spanish: ñ, ¿ and ¡, ´ and ¨ as dead keys (the key
/// after P), and @ on AltGr+Q.
const latam_keys = blk: {
    var keys = row(2, "1234567890'¿", "!\"#$%&/()=?¡") ++
        row(16, "qwertyuiop", "QWERTYUIOP") ++
        [_]Key{
            .{ .code = 26, .plain = dead_acute, .shifted = dead_diaeresis },
            .{ .code = 27, .plain = '+', .shifted = '*', .altgr = '~' },
        } ++
        row(30, "asdfghjkl", "ASDFGHJKL") ++
        [_]Key{
            .{ .code = 39, .plain = 'ñ', .shifted = 'Ñ' },
            .{ .code = 40, .plain = '{', .shifted = '[', .altgr = '^' },
            .{ .code = 41, .plain = '|', .shifted = '°', .altgr = '¬' },
            .{ .code = 43, .plain = '}', .shifted = ']', .altgr = '`' },
        } ++
        row(44, "zxcvbnm,.-", "ZXCVBNM;:_") ++
        [_]Key{
            .{ .code = 57, .plain = ' ', .shifted = ' ' },
            .{ .code = 86, .plain = '<', .shifted = '>' },
        };
    for (&keys) |*k| if (k.code == 16) {
        k.altgr = '@';
    };
    break :blk keys;
};

/// French (France), AZERTY: é è ç à on the number keys (the digits with
/// Shift), ^ and ¨ as dead keys, ù, and on AltGr ~ # { [ | ` \ ^ @ ] }
/// and €.
const fr_keys = blk: {
    var keys = row(2, "&é\"'(-è_çà)=", "1234567890°+") ++
        row(16, "azertyuiop", "AZERTYUIOP") ++
        [_]Key{
            .{ .code = 26, .plain = dead_circumflex, .shifted = dead_diaeresis },
            .{ .code = 27, .plain = '$', .shifted = '£', .altgr = '¤' },
        } ++
        row(30, "qsdfghjklm", "QSDFGHJKLM") ++
        [_]Key{
            .{ .code = 40, .plain = 'ù', .shifted = '%' },
            .{ .code = 41, .plain = '²', .shifted = '³' },
            .{ .code = 43, .plain = '*', .shifted = 'µ' },
        } ++
        row(44, "wxcvbn,;:!", "WXCVBN?./§") ++
        [_]Key{
            .{ .code = 57, .plain = ' ', .shifted = ' ' },
            .{ .code = 86, .plain = '<', .shifted = '>' },
        };
    for (&keys) |*k| k.altgr = switch (k.code) {
        3 => '~',
        4 => '#',
        5 => '{',
        6 => '[',
        7 => '|',
        8 => '`',
        9 => '\\',
        10 => '^',
        11 => '@',
        12 => ']',
        13 => '}',
        18 => '€',
        else => k.altgr,
    };
    break :blk keys;
};

/// German (Germany), QWERTZ: ß, ü, ö and ä, ^ ´ and ` as dead keys, and
/// on AltGr @ (Q), € (E), ² ³ { [ ] } \ ~ | and µ.
const de_keys = blk: {
    var keys = row(2, "1234567890ß", "!\"§$%&/()=?") ++
        [_]Key{.{ .code = 13, .plain = dead_acute, .shifted = dead_grave }} ++
        row(16, "qwertzuiop", "QWERTZUIOP") ++
        [_]Key{
            .{ .code = 26, .plain = 'ü', .shifted = 'Ü' },
            .{ .code = 27, .plain = '+', .shifted = '*', .altgr = '~' },
        } ++
        row(30, "asdfghjkl", "ASDFGHJKL") ++
        [_]Key{
            .{ .code = 39, .plain = 'ö', .shifted = 'Ö' },
            .{ .code = 40, .plain = 'ä', .shifted = 'Ä' },
            .{ .code = 41, .plain = dead_circumflex, .shifted = '°' },
            .{ .code = 43, .plain = '#', .shifted = '\'' },
        } ++
        row(44, "yxcvbnm,.-", "YXCVBNM;:_") ++
        [_]Key{
            .{ .code = 57, .plain = ' ', .shifted = ' ' },
            .{ .code = 86, .plain = '<', .shifted = '>', .altgr = '|' },
        };
    for (&keys) |*k| k.altgr = switch (k.code) {
        3 => '²',
        4 => '³',
        8 => '{',
        9 => '[',
        10 => ']',
        11 => '}',
        12 => '\\',
        16 => '@',
        18 => '€',
        50 => 'µ',
        else => k.altgr,
    };
    break :blk keys;
};

/// Portuguese (Brazil), ABNT2: ç, ´ ` ~ ^ and ¨ as dead keys, and on
/// AltGr / ? ° (Q W E), ¹ ² ³ £ ¢ ¬ §, ª and º.
const br_keys = blk: {
    var keys = row(2, "12345", "!@#$%") ++
        [_]Key{.{ .code = 7, .plain = '6', .shifted = dead_diaeresis }} ++
        row(8, "7890-=", "&*()_+") ++
        row(16, "qwertyuiop", "QWERTYUIOP") ++
        [_]Key{
            .{ .code = 26, .plain = dead_acute, .shifted = dead_grave },
            .{ .code = 27, .plain = '[', .shifted = '{', .altgr = 'ª' },
        } ++
        row(30, "asdfghjkl", "ASDFGHJKL") ++
        [_]Key{
            .{ .code = 39, .plain = 'ç', .shifted = 'Ç' },
            .{ .code = 40, .plain = dead_tilde, .shifted = dead_circumflex },
            .{ .code = 41, .plain = '\'', .shifted = '"' },
            .{ .code = 43, .plain = ']', .shifted = '}', .altgr = 'º' },
        } ++
        row(44, "zxcvbnm,.;", "ZXCVBNM<>:") ++
        [_]Key{
            .{ .code = 57, .plain = ' ', .shifted = ' ' },
            .{ .code = 86, .plain = '\\', .shifted = '|' },
        };
    for (&keys) |*k| k.altgr = switch (k.code) {
        2 => '¹',
        3 => '²',
        4 => '³',
        5 => '£',
        6 => '¢',
        7 => '¬',
        13 => '§',
        16 => '/',
        17 => '?',
        18 => '°',
        else => k.altgr,
    };
    break :blk keys;
};

/// Portuguese (Portugal): ç, º and ª, ´ ` ~ and ^ as dead keys, « and »,
/// and on AltGr @ £ § { [ ] } and €.
const pt_keys = blk: {
    var keys = row(2, "1234567890'«", "!\"#$%&/()=?»") ++
        row(16, "qwertyuiop", "QWERTYUIOP") ++
        [_]Key{
            .{ .code = 26, .plain = '+', .shifted = '*' },
            .{ .code = 27, .plain = dead_acute, .shifted = dead_grave },
        } ++
        row(30, "asdfghjkl", "ASDFGHJKL") ++
        [_]Key{
            .{ .code = 39, .plain = 'ç', .shifted = 'Ç' },
            .{ .code = 40, .plain = 'º', .shifted = 'ª' },
            .{ .code = 41, .plain = '\\', .shifted = '|' },
            .{ .code = 43, .plain = dead_tilde, .shifted = dead_circumflex },
        } ++
        row(44, "zxcvbnm,.-", "ZXCVBNM;:_") ++
        [_]Key{
            .{ .code = 57, .plain = ' ', .shifted = ' ' },
            .{ .code = 86, .plain = '<', .shifted = '>' },
        };
    for (&keys) |*k| k.altgr = switch (k.code) {
        3 => '@',
        4 => '£',
        5 => '§',
        8 => '{',
        9 => '[',
        10 => ']',
        11 => '}',
        18 => '€',
        else => k.altgr,
    };
    break :blk keys;
};

// --- Accents typed with dead keys ------------------------------------------------

/// Dead keys, as the combining accents they put on the next letter.
pub const dead_grave: u21 = 0x300;
pub const dead_acute: u21 = 0x301;
pub const dead_circumflex: u21 = 0x302;
pub const dead_tilde: u21 = 0x303;
pub const dead_diaeresis: u21 = 0x308;
/// Vietnamese's hỏi and nặng tones.
pub const dead_hook: u21 = 0x309;
pub const dead_belowdot: u21 = 0x323;

/// Whether a key types a dead key (an accent for the next letter).
pub fn isDead(c: u21) bool {
    return switch (c) {
        dead_grave, dead_acute, dead_circumflex, dead_tilde, dead_diaeresis, dead_hook, dead_belowdot => true,
        else => false,
    };
}

/// Vietnamese's vowels, each then with its tones: huyền (grave), sắc
/// (acute), hỏi (hook), ngã (tilde) and nặng (dot below).
const vietnamese_vowels = [_][6]u21{
    .{ 'a', 'à', 'á', 'ả', 'ã', 'ạ' },
    .{ 'ă', 'ằ', 'ắ', 'ẳ', 'ẵ', 'ặ' },
    .{ 'â', 'ầ', 'ấ', 'ẩ', 'ẫ', 'ậ' },
    .{ 'e', 'è', 'é', 'ẻ', 'ẽ', 'ẹ' },
    .{ 'ê', 'ề', 'ế', 'ể', 'ễ', 'ệ' },
    .{ 'i', 'ì', 'í', 'ỉ', 'ĩ', 'ị' },
    .{ 'o', 'ò', 'ó', 'ỏ', 'õ', 'ọ' },
    .{ 'ô', 'ồ', 'ố', 'ổ', 'ỗ', 'ộ' },
    .{ 'ơ', 'ờ', 'ớ', 'ở', 'ỡ', 'ợ' },
    .{ 'u', 'ù', 'ú', 'ủ', 'ũ', 'ụ' },
    .{ 'ư', 'ừ', 'ứ', 'ử', 'ữ', 'ự' },
    .{ 'y', 'ỳ', 'ý', 'ỷ', 'ỹ', 'ỵ' },
};

/// A vowel with a Vietnamese tone (as `dead` puts it), its capital too.
fn vietnameseTone(dead: u21, c: u21) ?u21 {
    const tone: usize = switch (dead) {
        dead_grave => 1,
        dead_acute => 2,
        dead_hook => 3,
        dead_tilde => 4,
        dead_belowdot => 5,
        else => return null,
    };
    for (vietnamese_vowels) |v| {
        if (v[0] == c) return v[tone];
        if (capital(v[0]) == c) return capital(v[tone]);
    }
    return null;
}

/// `dead` then `c`: the letter with the accent, if there is one (é), or
/// the accent alone if `c` is a space or the dead key again; null if they
/// do not go together (the accent and the key are then typed as they are).
pub fn compose(dead: u21, c: u21) ?u21 {
    if (c == ' ' or c == dead) return spacing(dead);
    if (vietnameseTone(dead, c)) |t| return t;
    const bases = "aeiouAEIOUnNcC";
    const table = switch (dead) {
        dead_acute => "áéíóúÁÉÍÓÚ",
        dead_grave => "àèìòùÀÈÌÒÙ",
        dead_circumflex => "âêîôûÂÊÎÔÛ",
        dead_diaeresis => "äëïöüÄËÏÖÜ",
        dead_tilde => "ãẽĩõũÃẼĨÕŨñÑ",
        else => return null,
    };
    const at = std.mem.indexOfScalar(u8, bases, std.math.cast(u8, c) orelse return null) orelse return null;
    var it = (std.unicode.Utf8View.init(table) catch return null).iterator();
    var i: usize = 0;
    while (it.nextCodepoint()) |cp| : (i += 1) if (i == at) return cp;
    return null;
}

/// A dead key's accent on its own (typed with a space).
pub fn spacing(dead: u21) u21 {
    return switch (dead) {
        dead_grave => '`',
        dead_acute => '´',
        dead_circumflex => '^',
        dead_tilde => '~',
        dead_diaeresis => '¨',
        dead_hook => '?',
        dead_belowdot => '.',
        else => dead,
    };
}

/// A letter (as Caps Lock shifts): a to z, ñ and ç.
pub fn isLetter(c: u21) bool {
    return (c >= 'a' and c <= 'z') or c == 'ñ' or c == 'ç';
}

// --- The choice, kept ------------------------------------------------------------

/// Where the choice is kept (written by the system manager, readable by
/// everyone).
pub const settings_file = "/data/system/locale";

pub const Settings = struct {
    language: Language = .en_us,
    keyboard: Keyboard = .us,
    timezone: TimeZone = .utc,

    /// The language packs the language and keyboard want (each once).
    pub fn languagePacks(s: Settings) Packs {
        var packs: Packs = .{};
        if (s.language.languagePack()) |code| packs.add(code);
        if (s.keyboard.languagePack()) |code| packs.add(code);
        return packs;
    }

    pub const Packs = struct {
        codes: [2][]const u8 = undefined,
        len: usize = 0,

        fn add(p: *Packs, code: []const u8) void {
            for (p.slice()) |have| if (std.mem.eql(u8, have, code)) return;
            p.codes[p.len] = code;
            p.len += 1;
        }

        pub fn slice(p: *const Packs) []const []const u8 {
            return p.codes[0..p.len];
        }
    };

    /// "language en-GB\nkeyboard gb\ntimezone Europe/London\n"; what is
    /// missing or not known stays as it is by default.
    pub fn parse(text_: []const u8) Settings {
        var s: Settings = .{};
        var lines = std.mem.tokenizeScalar(u8, text_, '\n');
        while (lines.next()) |line| {
            var f = std.mem.tokenizeScalar(u8, line, ' ');
            const key = f.next() orelse continue;
            const value = f.next() orelse continue;
            if (std.mem.eql(u8, key, "language")) {
                if (Language.fromCode(value)) |l| s.language = l;
            } else if (std.mem.eql(u8, key, "keyboard")) {
                if (Keyboard.fromCode(value)) |k| s.keyboard = k;
            } else if (std.mem.eql(u8, key, "timezone")) {
                if (TimeZone.fromName(value)) |z| s.timezone = z;
            }
        }
        return s;
    }

    pub fn write(s: Settings, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "language {s}\nkeyboard {s}\ntimezone {s}\n", .{ s.language.code(), s.keyboard.code(), s.timezone.name() }) catch "";
    }
};

/// The settings kept (the defaults, if there are none yet).
pub fn load() Settings {
    return loadFrom(settings_file);
}

pub fn loadFrom(path: [*:0]const u8) Settings {
    const rc = linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return .{};
    const fd: linux.fd_t = @intCast(rc);
    defer _ = linux.close(fd);
    var buf: [256]u8 = undefined;
    const n = linux.read(fd, &buf, buf.len);
    if (linux.errno(n) != .SUCCESS) return .{};
    return Settings.parse(buf[0..n]);
}

// --- What the app shows -------------------------------------------------------------

/// The language the app's text and formats are in (apps set it from the
/// settings: British English, the text's own, until they do).
pub var current: Language = .en_gb;

/// `s` (Dazzle's British English) in the current language.
pub fn text(comptime s: []const u8) []const u8 {
    return switch (current) {
        inline else => |l| comptime textIn(l, s),
    };
}

/// `fmt` (a format, in British English) in the current language, with
/// `args`, into `buf`: the translation keeps the format's arguments, in
/// order.
pub fn bufPrint(buf: []u8, comptime fmt: []const u8, args: anytype) []const u8 {
    return switch (current) {
        inline else => |l| std.fmt.bufPrint(buf, comptime textIn(l, fmt), args) catch "",
    };
}

/// `s` in language `l`. Every text shown in Spanish has its translation
/// (spanish.zig): one missing is an error when it is built.
pub fn textIn(comptime l: Language, comptime s: []const u8) []const u8 {
    @setEvalBranchQuota(1_000_000);
    if (l == .en_us) return lookup(&us_spelling, s) orelse s;
    if (l.family() == .english or !hasWords(s)) return s;
    // The country's own words, if it has any for it, then the language's.
    const own: ?[]const u8 = switch (l) {
        .es_es => lookup(&spanish.spain, s),
        .fr_ca => lookup(&french.canada, s),
        .pt_pt => lookup(&portuguese.portugal, s),
        .zh_tw => lookup(&chinese_traditional.taiwan, s),
        else => null,
    };
    if (own) |t| return t;
    const t = switch (l.family()) {
        .english => unreachable,
        .spanish => lookup(&spanish.latin_america, s),
        .chinese => lookup(&chinese.simplified, s),
        .french => lookup(&french.france, s),
        .german => lookup(&german.germany, s),
        .portuguese => lookup(&portuguese.brazil, s),
        .japanese => lookup(&japanese.japan, s),
        .arabic => lookup(&arabic.arabic, s),
        .maori => lookup(&maori.maori, s),
        .samoan => lookup(&samoan.samoan, s),
        .tongan => lookup(&tongan.tongan, s),
        .hindi => lookup(&hindi.hindi, s),
        .marathi => lookup(&marathi.marathi, s),
        .bengali => lookup(&bengali.bengali, s),
        .telugu => lookup(&telugu.telugu, s),
        .tamil => lookup(&tamil.tamil, s),
        .urdu => lookup(&urdu.urdu, s),
        .russian => lookup(&russian.russian, s),
        .ukrainian => lookup(&ukrainian.ukrainian, s),
        .turkish => lookup(&turkish.turkish, s),
        .vietnamese => lookup(&vietnamese.vietnamese, s),
        .indonesian => lookup(&indonesian.indonesian, s),
        .italian => lookup(&italian.italian, s),
        .persian => lookup(&persian.persian, s),
        .punjabi => lookup(&punjabi.punjabi, s),
        .gujarati => lookup(&gujarati.gujarati, s),
        .kannada => lookup(&kannada.kannada, s),
        .thai => lookup(&thai.thai, s),
        .malayalam => lookup(&malayalam.malayalam, s),
        .odia => lookup(&odia.odia, s),
        .korean => lookup(&korean.korean, s),
        .swahili => lookup(&swahili.swahili, s),
        .polish => lookup(&polish.polish, s),
        .malay => lookup(&malay.malay, s),
        .dutch => lookup(&dutch.dutch, s),
        .romanian => lookup(&romanian.romanian, s),
        .nepali => lookup(&nepali.nepali, s),
    };
    return t orelse @compileError("no " ++ @tagName(l.family()) ++ " for \"" ++ s ++ "\" (see " ++ @tagName(l.family()) ++ ".zig)");
}

/// Whether `s` has words to translate: letters outside its format's
/// arguments ("{s} · {s}" has none).
fn hasWords(comptime s: []const u8) bool {
    var in_arg = false;
    for (s) |c| {
        if (c == '{') in_arg = true else if (c == '}') in_arg = false else if (!in_arg and std.ascii.isAlphabetic(c)) return true;
    }
    return false;
}

fn lookup(table: []const [2][]const u8, comptime s: []const u8) ?[]const u8 {
    for (table) |pair| if (std.mem.eql(u8, pair[0], s)) return pair[1];
    return null;
}

/// The Spanish translations.
pub const spanish = @import("spanish.zig");
/// The other languages' translations.
pub const chinese = @import("chinese.zig");
pub const french = @import("french.zig");
pub const german = @import("german.zig");
pub const portuguese = @import("portuguese.zig");
pub const japanese = @import("japanese.zig");
pub const arabic = @import("arabic.zig");
pub const maori = @import("maori.zig");
pub const samoan = @import("samoan.zig");
pub const tongan = @import("tongan.zig");
pub const hindi = @import("hindi.zig");
pub const nepali = @import("nepali.zig");
pub const chinese_traditional = @import("chinese_traditional.zig");
pub const marathi = @import("marathi.zig");
pub const bengali = @import("bengali.zig");
pub const telugu = @import("telugu.zig");
pub const tamil = @import("tamil.zig");
pub const urdu = @import("urdu.zig");
pub const russian = @import("russian.zig");
pub const ukrainian = @import("ukrainian.zig");
pub const turkish = @import("turkish.zig");
pub const vietnamese = @import("vietnamese.zig");
pub const indonesian = @import("indonesian.zig");
pub const italian = @import("italian.zig");
pub const persian = @import("persian.zig");
pub const punjabi = @import("punjabi.zig");
pub const gujarati = @import("gujarati.zig");
pub const kannada = @import("kannada.zig");
pub const thai = @import("thai.zig");
pub const malayalam = @import("malayalam.zig");
pub const odia = @import("odia.zig");
pub const korean = @import("korean.zig");
pub const swahili = @import("swahili.zig");
pub const polish = @import("polish.zig");
pub const malay = @import("malay.zig");
pub const dutch = @import("dutch.zig");
pub const romanian = @import("romanian.zig");

/// The kinds of language, by their words and ways.
pub const Family = enum { english, spanish, chinese, french, german, portuguese, japanese, arabic, maori, samoan, tongan, hindi, marathi, bengali, telugu, tamil, urdu, russian, ukrainian, turkish, vietnamese, indonesian, italian, persian, punjabi, gujarati, korean, swahili, polish, malay, dutch, romanian, nepali, kannada, malayalam, odia, thai };

/// American spelling, where it differs (Canada spells as Britain does).
const us_spelling = [_][2][]const u8{
    .{ "colour", "color" },
    .{ "16-bit colour", "16-bit color" },
};

/// A language's words for the calendar, and how its dates are written.
const Calendar = struct {
    months: [12][]const u8,
    months_long: [12][]const u8,
    weekdays: [7][]const u8,
    /// The days as said after "on" ("в субботу"), where that is not as
    /// `weekdays` has them.
    weekdays_on: ?[7][]const u8 = null,
    today: []const u8,
    yesterday: []const u8,
};

const calendars = std.enums.directEnumArray(Family, Calendar, 0, .{
    .english = .{
        .months = .{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" },
        .months_long = .{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" },
        .weekdays = .{ "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" },
        .today = "Today",
        .yesterday = "Yesterday",
    },
    // Spanish, French and Portuguese write them in lower case.
    .spanish = .{
        .months = .{ "ene", "feb", "mar", "abr", "may", "jun", "jul", "ago", "sept", "oct", "nov", "dic" },
        .months_long = .{ "enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre" },
        .weekdays = .{ "domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado" },
        .today = "Hoy",
        .yesterday = "Ayer",
    },
    .chinese = .{
        .months = .{ "1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月", "9月", "10月", "11月", "12月" },
        .months_long = .{ "1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月", "9月", "10月", "11月", "12月" },
        .weekdays = .{ "星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六" },
        .today = "今天",
        .yesterday = "昨天",
    },
    .french = .{
        .months = .{ "janv.", "févr.", "mars", "avr.", "mai", "juin", "juil.", "août", "sept.", "oct.", "nov.", "déc." },
        .months_long = .{ "janvier", "février", "mars", "avril", "mai", "juin", "juillet", "août", "septembre", "octobre", "novembre", "décembre" },
        .weekdays = .{ "dimanche", "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi" },
        .today = "Aujourd’hui",
        .yesterday = "Hier",
    },
    .german = .{
        .months = .{ "Jan.", "Feb.", "März", "Apr.", "Mai", "Juni", "Juli", "Aug.", "Sept.", "Okt.", "Nov.", "Dez." },
        .months_long = .{ "Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August", "September", "Oktober", "November", "Dezember" },
        .weekdays = .{ "Sonntag", "Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag" },
        .today = "Heute",
        .yesterday = "Gestern",
    },
    .portuguese = .{
        .months = .{ "jan.", "fev.", "mar.", "abr.", "mai.", "jun.", "jul.", "ago.", "set.", "out.", "nov.", "dez." },
        .months_long = .{ "janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro" },
        .weekdays = .{ "domingo", "segunda-feira", "terça-feira", "quarta-feira", "quinta-feira", "sexta-feira", "sábado" },
        .today = "Hoje",
        .yesterday = "Ontem",
    },
    .japanese = .{
        .months = .{ "1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月", "9月", "10月", "11月", "12月" },
        .months_long = .{ "1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月", "9月", "10月", "11月", "12月" },
        .weekdays = .{ "日曜日", "月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日" },
        .today = "今日",
        .yesterday = "昨日",
    },
    // Egypt's names for the months.
    .arabic = .{
        .months = .{ "يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر" },
        .months_long = .{ "يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر" },
        .weekdays = .{ "الأحد", "الاثنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت" },
        .today = "اليوم",
        .yesterday = "أمس",
    },
    // The Māori months (Kohitātea, the first) and days (Rātapu, Sunday).
    .maori = .{
        .months = .{ "Kohi", "Hui", "Pou", "Pae", "Hara", "Pipi", "Hōngo", "Here", "Mahu", "Nuku", "Rangi", "Haki" },
        .months_long = .{ "Kohitātea", "Huitanguru", "Poutūterangi", "Paengawhāwhā", "Haratua", "Pipiri", "Hōngongoi", "Hereturikōkā", "Mahuru", "Whiringa-ā-nuku", "Whiringa-ā-rangi", "Hakihea" },
        .weekdays = .{ "Rātapu", "Rāhina", "Rātū", "Rāapa", "Rāpare", "Rāmere", "Rāhoroi" },
        .today = "Tēnei rā",
        .yesterday = "Inanahi",
    },
    .samoan = .{
        .months = .{ "Ian", "Fep", "Mat", "Ape", "Me", "Iun", "Iul", "Auk", "Set", "Oke", "Nov", "Tes" },
        .months_long = .{ "Ianuari", "Fepuari", "Mati", "Aperila", "Me", "Iuni", "Iulai", "Aukuso", "Setema", "Oketopa", "Novema", "Tesema" },
        .weekdays = .{ "Aso Sā", "Aso Gafua", "Aso Lua", "Aso Lulu", "Aso Tofi", "Aso Faraile", "Aso Toʻonaʻi" },
        .today = "Aso nei",
        .yesterday = "Ananafi",
    },
    .tongan = .{
        .months = .{ "Sān", "Fēp", "Maʻa", "ʻEpe", "Mē", "Sun", "Siu", "ʻAok", "Sep", "ʻOka", "Nōv", "Tīs" },
        .months_long = .{ "Sānuali", "Fēpueli", "Maʻasi", "ʻEpeleli", "Mē", "Sune", "Siulai", "ʻAokosi", "Sepitema", "ʻOkatopa", "Nōvema", "Tīsema" },
        .weekdays = .{ "Sāpate", "Mōnite", "Tūsite", "Pulelulu", "Tuʻapulelulu", "Falaite", "Tokonaki" },
        .today = "ʻAho ni",
        .yesterday = "ʻAneafi",
    },
    .hindi = .{
        .months = .{ "जन॰", "फ़र॰", "मार्च", "अप्रैल", "मई", "जून", "जुल॰", "अग॰", "सित॰", "अक्तू॰", "नव॰", "दिस॰" },
        .months_long = .{ "जनवरी", "फ़रवरी", "मार्च", "अप्रैल", "मई", "जून", "जुलाई", "अगस्त", "सितंबर", "अक्तूबर", "नवंबर", "दिसंबर" },
        .weekdays = .{ "रविवार", "सोमवार", "मंगलवार", "बुधवार", "गुरुवार", "शुक्रवार", "शनिवार" },
        .today = "आज",
        .yesterday = "कल",
    },
    .marathi = .{
        .months = .{ "जाने", "फेब्रु", "मार्च", "एप्रि", "मे", "जून", "जुलै", "ऑग", "सप्टें", "ऑक्टो", "नोव्हें", "डिसें" },
        .months_long = .{ "जानेवारी", "फेब्रुवारी", "मार्च", "एप्रिल", "मे", "जून", "जुलै", "ऑगस्ट", "सप्टेंबर", "ऑक्टोबर", "नोव्हेंबर", "डिसेंबर" },
        .weekdays = .{ "रविवार", "सोमवार", "मंगळवार", "बुधवार", "गुरुवार", "शुक्रवार", "शनिवार" },
        .today = "आज",
        .yesterday = "काल",
    },
    .bengali = .{
        .months = .{ "জানু", "ফেব", "মার্চ", "এপ্রি", "মে", "জুন", "জুলাই", "আগ", "সেপ", "অক্টো", "নভে", "ডিসে" },
        .months_long = .{ "জানুয়ারী", "ফেব্রুয়ারী", "মার্চ", "এপ্রিল", "মে", "জুন", "জুলাই", "আগস্ট", "সেপ্টেম্বর", "অক্টোবর", "নভেম্বর", "ডিসেম্বর" },
        .weekdays = .{ "রবিবার", "সোমবার", "মঙ্গলবার", "বুধবার", "বৃহস্পতিবার", "শুক্রবার", "শনিবার" },
        .today = "আজ",
        .yesterday = "গতকাল",
    },
    .telugu = .{
        .months = .{ "జన", "ఫిబ్ర", "మార్చి", "ఏప్రి", "మే", "జూన్", "జులై", "ఆగ", "సెప్టెం", "అక్టో", "నవం", "డిసెం" },
        .months_long = .{ "జనవరి", "ఫిబ్రవరి", "మార్చి", "ఏప్రిల్", "మే", "జూన్", "జులై", "ఆగస్టు", "సెప్టెంబర్", "అక్టోబర్", "నవంబర్", "డిసెంబర్" },
        .weekdays = .{ "ఆదివారం", "సోమవారం", "మంగళవారం", "బుధవారం", "గురువారం", "శుక్రవారం", "శనివారం" },
        .today = "ఈ రోజు",
        .yesterday = "నిన్న",
    },
    .tamil = .{
        .months = .{ "ஜன.", "பிப்.", "மார்.", "ஏப்.", "மே", "ஜூன்", "ஜூலை", "ஆக.", "செப்.", "அக்.", "நவ.", "டிச." },
        .months_long = .{ "ஜனவரி", "பிப்ரவரி", "மார்ச்", "ஏப்ரல்", "மே", "ஜூன்", "ஜூலை", "ஆகஸ்ட்", "செப்டம்பர்", "அக்டோபர்", "நவம்பர்", "டிசம்பர்" },
        .weekdays = .{ "ஞாயிறு", "திங்கள்", "செவ்வாய்", "புதன்", "வியாழன்", "வெள்ளி", "சனி" },
        .today = "இன்று",
        .yesterday = "நேற்று",
    },
    .urdu = .{
        .months = .{ "جنوری", "فروری", "مارچ", "اپریل", "مئی", "جون", "جولائی", "اگست", "ستمبر", "اکتوبر", "نومبر", "دسمبر" },
        .months_long = .{ "جنوری", "فروری", "مارچ", "اپریل", "مئی", "جون", "جولائی", "اگست", "ستمبر", "اکتوبر", "نومبر", "دسمبر" },
        .weekdays = .{ "اتوار", "پیر", "منگل", "بدھ", "جمعرات", "جمعہ", "ہفتہ" },
        .today = "آج",
        .yesterday = "کل",
    },
    // Russian and Ukrainian write the months as of a day (октября).
    .russian = .{
        .months = .{ "янв.", "февр.", "мар.", "апр.", "мая", "июн.", "июл.", "авг.", "сент.", "окт.", "нояб.", "дек." },
        .months_long = .{ "января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября", "ноября", "декабря" },
        .weekdays = .{ "воскресенье", "понедельник", "вторник", "среда", "четверг", "пятница", "суббота" },
        .weekdays_on = .{ "воскресенье", "понедельник", "вторник", "среду", "четверг", "пятницу", "субботу" },
        .today = "Сегодня",
        .yesterday = "Вчера",
    },
    .ukrainian = .{
        .months = .{ "січ.", "лют.", "бер.", "квіт.", "трав.", "черв.", "лип.", "серп.", "вер.", "жовт.", "лист.", "груд." },
        .months_long = .{ "січня", "лютого", "березня", "квітня", "травня", "червня", "липня", "серпня", "вересня", "жовтня", "листопада", "грудня" },
        .weekdays = .{ "неділя", "понеділок", "вівторок", "середа", "четвер", "пʼятниця", "субота" },
        .weekdays_on = .{ "неділю", "понеділок", "вівторок", "середу", "четвер", "пʼятницю", "суботу" },
        .today = "Сьогодні",
        .yesterday = "Учора",
    },
    .turkish = .{
        .months = .{ "Oca", "Şub", "Mar", "Nis", "May", "Haz", "Tem", "Ağu", "Eyl", "Eki", "Kas", "Ara" },
        .months_long = .{ "Ocak", "Şubat", "Mart", "Nisan", "Mayıs", "Haziran", "Temmuz", "Ağustos", "Eylül", "Ekim", "Kasım", "Aralık" },
        .weekdays = .{ "Pazar", "Pazartesi", "Salı", "Çarşamba", "Perşembe", "Cuma", "Cumartesi" },
        .today = "Bugün",
        .yesterday = "Dün",
    },
    .vietnamese = .{
        .months = .{ "thg 1", "thg 2", "thg 3", "thg 4", "thg 5", "thg 6", "thg 7", "thg 8", "thg 9", "thg 10", "thg 11", "thg 12" },
        .months_long = .{ "tháng 1", "tháng 2", "tháng 3", "tháng 4", "tháng 5", "tháng 6", "tháng 7", "tháng 8", "tháng 9", "tháng 10", "tháng 11", "tháng 12" },
        .weekdays = .{ "Chủ Nhật", "Thứ Hai", "Thứ Ba", "Thứ Tư", "Thứ Năm", "Thứ Sáu", "Thứ Bảy" },
        .today = "Hôm nay",
        .yesterday = "Hôm qua",
    },
    .indonesian = .{
        .months = .{ "Jan", "Feb", "Mar", "Apr", "Mei", "Jun", "Jul", "Agu", "Sep", "Okt", "Nov", "Des" },
        .months_long = .{ "Januari", "Februari", "Maret", "April", "Mei", "Juni", "Juli", "Agustus", "September", "Oktober", "November", "Desember" },
        .weekdays = .{ "Minggu", "Senin", "Selasa", "Rabu", "Kamis", "Jumat", "Sabtu" },
        .today = "Hari ini",
        .yesterday = "Kemarin",
    },
    // Italian writes them in lower case.
    .italian = .{
        .months = .{ "gen", "feb", "mar", "apr", "mag", "giu", "lug", "ago", "set", "ott", "nov", "dic" },
        .months_long = .{ "gennaio", "febbraio", "marzo", "aprile", "maggio", "giugno", "luglio", "agosto", "settembre", "ottobre", "novembre", "dicembre" },
        .weekdays = .{ "domenica", "lunedì", "martedì", "mercoledì", "giovedì", "venerdì", "sabato" },
        .today = "Oggi",
        .yesterday = "Ieri",
    },
    // Iran's: the Solar Hijri months (Farvardin, the first, starting at the
    // March equinox; see `solarHijri`).
    .persian = .{
        .months = .{ "فروردین", "اردیبهشت", "خرداد", "تیر", "مرداد", "شهریور", "مهر", "آبان", "آذر", "دی", "بهمن", "اسفند" },
        .months_long = .{ "فروردین", "اردیبهشت", "خرداد", "تیر", "مرداد", "شهریور", "مهر", "آبان", "آذر", "دی", "بهمن", "اسفند" },
        .weekdays = .{ "یکشنبه", "دوشنبه", "سه‌شنبه", "چهارشنبه", "پنجشنبه", "جمعه", "شنبه" },
        .today = "امروز",
        .yesterday = "دیروز",
    },
    .punjabi = .{
        .months = .{ "ਜਨ", "ਫ਼ਰ", "ਮਾਰਚ", "ਅਪ੍ਰੈ", "ਮਈ", "ਜੂਨ", "ਜੁਲਾ", "ਅਗ", "ਸਤੰ", "ਅਕਤੂ", "ਨਵੰ", "ਦਸੰ" },
        .months_long = .{ "ਜਨਵਰੀ", "ਫ਼ਰਵਰੀ", "ਮਾਰਚ", "ਅਪ੍ਰੈਲ", "ਮਈ", "ਜੂਨ", "ਜੁਲਾਈ", "ਅਗਸਤ", "ਸਤੰਬਰ", "ਅਕਤੂਬਰ", "ਨਵੰਬਰ", "ਦਸੰਬਰ" },
        .weekdays = .{ "ਐਤਵਾਰ", "ਸੋਮਵਾਰ", "ਮੰਗਲਵਾਰ", "ਬੁੱਧਵਾਰ", "ਵੀਰਵਾਰ", "ਸ਼ੁੱਕਰਵਾਰ", "ਸ਼ਨਿੱਚਰਵਾਰ" },
        .today = "ਅੱਜ",
        .yesterday = "ਕੱਲ੍ਹ",
    },
    .gujarati = .{
        .months = .{ "જાન્યુ", "ફેબ્રુ", "માર્ચ", "એપ્રિલ", "મે", "જૂન", "જુલાઈ", "ઑગસ્ટ", "સપ્ટે", "ઑક્ટો", "નવે", "ડિસે" },
        .months_long = .{ "જાન્યુઆરી", "ફેબ્રુઆરી", "માર્ચ", "એપ્રિલ", "મે", "જૂન", "જુલાઈ", "ઑગસ્ટ", "સપ્ટેમ્બર", "ઑક્ટોબર", "નવેમ્બર", "ડિસેમ્બર" },
        .weekdays = .{ "રવિવાર", "સોમવાર", "મંગળવાર", "બુધવાર", "ગુરુવાર", "શુક્રવાર", "શનિવાર" },
        .today = "આજે",
        .yesterday = "ગઈકાલે",
    },
    .korean = .{
        .months = .{ "1월", "2월", "3월", "4월", "5월", "6월", "7월", "8월", "9월", "10월", "11월", "12월" },
        .months_long = .{ "1월", "2월", "3월", "4월", "5월", "6월", "7월", "8월", "9월", "10월", "11월", "12월" },
        .weekdays = .{ "일요일", "월요일", "화요일", "수요일", "목요일", "금요일", "토요일" },
        .today = "오늘",
        .yesterday = "어제",
    },
    .swahili = .{
        .months = .{ "Jan", "Feb", "Mac", "Apr", "Mei", "Jun", "Jul", "Ago", "Sep", "Okt", "Nov", "Des" },
        .months_long = .{ "Januari", "Februari", "Machi", "Aprili", "Mei", "Juni", "Julai", "Agosti", "Septemba", "Oktoba", "Novemba", "Desemba" },
        .weekdays = .{ "Jumapili", "Jumatatu", "Jumanne", "Jumatano", "Alhamisi", "Ijumaa", "Jumamosi" },
        .today = "Leo",
        .yesterday = "Jana",
    },
    // Polish writes them in lower case, a date's month as "of" it
    // (października).
    .polish = .{
        .months = .{ "sty", "lut", "mar", "kwi", "maj", "cze", "lip", "sie", "wrz", "paź", "lis", "gru" },
        .months_long = .{ "stycznia", "lutego", "marca", "kwietnia", "maja", "czerwca", "lipca", "sierpnia", "września", "października", "listopada", "grudnia" },
        .weekdays = .{ "niedziela", "poniedziałek", "wtorek", "środa", "czwartek", "piątek", "sobota" },
        .today = "Dzisiaj",
        .yesterday = "Wczoraj",
    },
    .malay = .{
        .months = .{ "Jan", "Feb", "Mac", "Apr", "Mei", "Jun", "Jul", "Ogo", "Sep", "Okt", "Nov", "Dis" },
        .months_long = .{ "Januari", "Februari", "Mac", "April", "Mei", "Jun", "Julai", "Ogos", "September", "Oktober", "November", "Disember" },
        .weekdays = .{ "Ahad", "Isnin", "Selasa", "Rabu", "Khamis", "Jumaat", "Sabtu" },
        .today = "Hari ini",
        .yesterday = "Semalam",
    },
    // Dutch writes them in lower case.
    .dutch = .{
        .months = .{ "jan", "feb", "mrt", "apr", "mei", "jun", "jul", "aug", "sep", "okt", "nov", "dec" },
        .months_long = .{ "januari", "februari", "maart", "april", "mei", "juni", "juli", "augustus", "september", "oktober", "november", "december" },
        .weekdays = .{ "zondag", "maandag", "dinsdag", "woensdag", "donderdag", "vrijdag", "zaterdag" },
        .today = "Vandaag",
        .yesterday = "Gisteren",
    },
    // Romanian writes them in lower case.
    .romanian = .{
        .months = .{ "ian.", "feb.", "mar.", "apr.", "mai", "iun.", "iul.", "aug.", "sept.", "oct.", "nov.", "dec." },
        .months_long = .{ "ianuarie", "februarie", "martie", "aprilie", "mai", "iunie", "iulie", "august", "septembrie", "octombrie", "noiembrie", "decembrie" },
        .weekdays = .{ "duminică", "luni", "marți", "miercuri", "joi", "vineri", "sâmbătă" },
        .today = "Azi",
        .yesterday = "Ieri",
    },
    .nepali = .{
        .months = .{ "जनवरी", "फेब्रुअरी", "मार्च", "अप्रिल", "मे", "जुन", "जुलाई", "अगस्ट", "सेप्टेम्बर", "अक्टोबर", "नोभेम्बर", "डिसेम्बर" },
        .months_long = .{ "जनवरी", "फेब्रुअरी", "मार्च", "अप्रिल", "मे", "जुन", "जुलाई", "अगस्ट", "सेप्टेम्बर", "अक्टोबर", "नोभेम्बर", "डिसेम्बर" },
        .weekdays = .{ "आइतबार", "सोमबार", "मङ्गलबार", "बुधबार", "बिहिबार", "शुक्रबार", "शनिबार" },
        .today = "आज",
        .yesterday = "हिजो",
    },
    .thai = .{
        .months = .{ "ม.ค.", "ก.พ.", "มี.ค.", "เม.ย.", "พ.ค.", "มิ.ย.", "ก.ค.", "ส.ค.", "ก.ย.", "ต.ค.", "พ.ย.", "ธ.ค." },
        .months_long = .{ "มกราคม", "กุมภาพันธ์", "มีนาคม", "เมษายน", "พฤษภาคม", "มิถุนายน", "กรกฎาคม", "สิงหาคม", "กันยายน", "ตุลาคม", "พฤศจิกายน", "ธันวาคม" },
        .weekdays = .{ "วันอาทิตย์", "วันจันทร์", "วันอังคาร", "วันพุธ", "วันพฤหัสบดี", "วันศุกร์", "วันเสาร์" },
        .today = "วันนี้",
        .yesterday = "เมื่อวาน",
    },
    .kannada = .{
        .months = .{ "ಜನ", "ಫೆಬ್ರ", "ಮಾರ್ಚ್", "ಏಪ್ರಿ", "ಮೇ", "ಜೂನ್", "ಜುಲೈ", "ಆಗ", "ಸೆಪ್ಟೆಂ", "ಅಕ್ಟೋ", "ನವೆಂ", "ಡಿಸೆಂ" },
        .months_long = .{ "ಜನವರಿ", "ಫೆಬ್ರವರಿ", "ಮಾರ್ಚ್", "ಏಪ್ರಿಲ್", "ಮೇ", "ಜೂನ್", "ಜುಲೈ", "ಆಗಸ್ಟ್", "ಸೆಪ್ಟೆಂಬರ್", "ಅಕ್ಟೋಬರ್", "ನವೆಂಬರ್", "ಡಿಸೆಂಬರ್" },
        .weekdays = .{ "ಭಾನುವಾರ", "ಸೋಮವಾರ", "ಮಂಗಳವಾರ", "ಬುಧವಾರ", "ಗುರುವಾರ", "ಶುಕ್ರವಾರ", "ಶನಿವಾರ" },
        .today = "ಇಂದು",
        .yesterday = "ನಿನ್ನೆ",
    },
    .malayalam = .{
        .months = .{ "ജനു", "ഫെബ്രു", "മാർ", "ഏപ്രി", "മേയ്", "ജൂൺ", "ജൂലൈ", "ഓഗ", "സെപ്റ്റം", "ഒക്ടോ", "നവം", "ഡിസം" },
        .months_long = .{ "ജനുവരി", "ഫെബ്രുവരി", "മാർച്ച്", "ഏപ്രിൽ", "മേയ്", "ജൂൺ", "ജൂലൈ", "ഓഗസ്റ്റ്", "സെപ്റ്റംബർ", "ഒക്‌ടോബർ", "നവംബർ", "ഡിസംബർ" },
        .weekdays = .{ "ഞായറാഴ്‌ച", "തിങ്കളാഴ്‌ച", "ചൊവ്വാഴ്‌ച", "ബുധനാഴ്‌ച", "വ്യാഴാഴ്‌ച", "വെള്ളിയാഴ്‌ച", "ശനിയാഴ്‌ച" },
        .today = "ഇന്ന്",
        .yesterday = "ഇന്നലെ",
    },
    .odia = .{
        .months = .{ "ଜାନୁଆରୀ", "ଫେବୃଆରୀ", "ମାର୍ଚ୍ଚ", "ଅପ୍ରେଲ", "ମଇ", "ଜୁନ", "ଜୁଲାଇ", "ଅଗଷ୍ଟ", "ସେପ୍ଟେମ୍ବର", "ଅକ୍ଟୋବର", "ନଭେମ୍ବର", "ଡିସେମ୍ବର" },
        .months_long = .{ "ଜାନୁଆରୀ", "ଫେବୃଆରୀ", "ମାର୍ଚ୍ଚ", "ଅପ୍ରେଲ", "ମଇ", "ଜୁନ", "ଜୁଲାଇ", "ଅଗଷ୍ଟ", "ସେପ୍ଟେମ୍ବର", "ଅକ୍ଟୋବର", "ନଭେମ୍ବର", "ଡିସେମ୍ବର" },
        .weekdays = .{ "ରବିବାର", "ସୋମବାର", "ମଙ୍ଗଳବାର", "ବୁଧବାର", "ଗୁରୁବାର", "ଶୁକ୍ରବାର", "ଶନିବାର" },
        .today = "ଆଜି",
        .yesterday = "ଗତକାଲି",
    },
});

/// A date in the Solar Hijri calendar Iran keeps (the Gregorian `year`,
/// `month` and `day`, as Iran's): its year, month and day.
pub fn solarHijri(year: u32, month: u32, day: u32) struct { year: u32, month: u32, day: u32 } {
    const before = [12]i64{ 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 };
    const gy: i64 = year;
    const gy2 = if (month > 2) gy + 1 else gy;
    var days: i64 = 355666 + 365 * gy + @divFloor(gy2 + 3, 4) - @divFloor(gy2 + 99, 100) +
        @divFloor(gy2 + 399, 400) + day + before[@min(@max(month, 1), 12) - 1];
    var jy: i64 = -1595 + 33 * @divFloor(days, 12053);
    days = @mod(days, 12053);
    jy += 4 * @divFloor(days, 1461);
    days = @mod(days, 1461);
    if (days > 365) {
        jy += @divFloor(days - 1, 365);
        days = @mod(days - 1, 365);
    }
    // six months of 31 days, then of 30
    const jm, const jd = if (days < 186) .{ 1 + @divFloor(days, 31), 1 + @mod(days, 31) } else .{ 7 + @divFloor(days - 186, 30), 1 + @mod(days - 186, 30) };
    return .{ .year = @intCast(jy), .month = @intCast(jm), .day = @intCast(jd) };
}

fn calendar() *const Calendar {
    return &calendars[@intFromEnum(current.family())];
}

/// A day of the week's name (0: Sunday), in the current language.
pub fn weekdayName(d: u3) []const u8 {
    return calendar().weekdays[@min(d, 6)];
}

/// The day of the week `d` as said after "on" ("on {s} at {s}"): Russian's
/// "субботу" ("в субботу в 7:00") and Ukrainian's "суботу" ("у суботу о
/// 7:00"), otherwise as `weekdayName` has it.
pub fn weekdayOn(d: u3) []const u8 {
    const c = calendar();
    return (c.weekdays_on orelse c.weekdays)[@min(d, 6)];
}

/// The word for `n` things, `one` ("core") or `many` ("cores") as
/// translated. Russian and Ukrainian say `one` after 1, 21, 31… ("21
/// ядро"), their `few` form of `many` after 2–4, 22–24… ("2 ядра"), and
/// `many` otherwise ("5 ядер", "11 ядер").
pub fn countWord(n: u64, comptime one: []const u8, comptime many: []const u8) []const u8 {
    return switch (current) {
        inline else => |l| switch (comptime l.family()) {
            inline .russian, .ukrainian => |f| if (n % 10 == 1 and n % 100 != 11)
                comptime textIn(l, one)
            else if (n % 10 >= 2 and n % 10 <= 4 and (n % 100 < 12 or n % 100 > 14))
                comptime (lookup(if (f == .russian) &russian.few else &ukrainian.few, many) orelse textIn(l, many))
            else
                comptime textIn(l, many),
            else => if (n == 1) comptime textIn(l, one) else comptime textIn(l, many),
        },
    };
}

/// The ending a count's word takes: "s" for more than one (or none) in
/// English, Spanish, French and Portuguese ("5 minutes", "5 minutos");
/// none in Chinese or German (whose translations say the word whole).
pub fn plural(n: anytype) []const u8 {
    return switch (current.family()) {
        .english, .spanish, .french, .portuguese => if (n == 1) "" else "s",
        // their translations say the word whole, or abbreviated (Italian's
        // "min", Russian's "мин"), as it is for any number
        else => "",
    };
}

/// A date in full, with its day of the week: "Monday, 16 November 2026",
/// "lunes, 16 de noviembre de 2026", "lundi 16 novembre 2026",
/// "2026年11月16日 星期一" or "วันจันทร์ที่ 16 พฤศจิกายน พ.ศ. 2569".
pub fn formatFullDate(buf: []u8, weekday: u3, day: u32, month: u32, year: u32) []const u8 {
    var date_buf: [48]u8 = undefined;
    const date = formatLongDate(&date_buf, day, month, year);
    return switch (current.family()) {
        .chinese, .japanese, .turkish, .korean => std.fmt.bufPrint(buf, "{s} {s}", .{ date, weekdayName(weekday) }),
        .french, .italian, .persian, .dutch => std.fmt.bufPrint(buf, "{s} {s}", .{ weekdayName(weekday), date }),
        .arabic, .urdu => std.fmt.bufPrint(buf, "{s}، {s}", .{ weekdayName(weekday), date }),
        .thai => std.fmt.bufPrint(buf, "{s}ที่ {s}", .{ weekdayName(weekday), date }),
        else => std.fmt.bufPrint(buf, "{s}, {s}", .{ weekdayName(weekday), date }),
    } catch "";
}

/// A time of day: "18:05", "6:05 PM", "6:05 pm" or "6:05 p. m.".
pub fn formatClock(buf: []u8, hour: u32, minute: u32) []const u8 {
    const h12 = if (hour % 12 == 0) 12 else hour % 12;
    return switch (current.clock()) {
        .@"24_hour" => std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}", .{ hour, minute }),
        .@"12_hour_upper" => std.fmt.bufPrint(buf, "{d}:{d:0>2} {s}", .{ h12, minute, if (hour < 12) "AM" else "PM" }),
        .@"12_hour_lower" => std.fmt.bufPrint(buf, "{d}:{d:0>2} {s}", .{ h12, minute, if (hour < 12) "am" else "pm" }),
        .@"12_hour_spanish" => std.fmt.bufPrint(buf, "{d}:{d:0>2} {s}", .{ h12, minute, if (hour < 12) "a. m." else "p. m." }),
        .@"12_hour_arabic" => std.fmt.bufPrint(buf, "{d}:{d:0>2} {s}", .{ h12, minute, if (hour < 12) "ص" else "م" }),
        .@"12_hour_korean" => std.fmt.bufPrint(buf, "{s} {d}:{d:0>2}", .{ if (hour < 12) "오전" else "오후", h12, minute }),
        .@"12_hour_malay" => std.fmt.bufPrint(buf, "{d}:{d:0>2} {s}", .{ h12, minute, if (hour < 12) "PG" else "PTG" }),
        .@"12_hour_chinese" => std.fmt.bufPrint(buf, "{s}{d}:{d:0>2}", .{ if (hour < 12) "上午" else "下午", h12, minute }),
    } catch "";
}

/// A date: "7 Oct", "Oct 7", "7 oct", "7. Okt." or "10月7日", with the
/// year ("7 Oct 2025", "Oct 7, 2025", "2025年10月7日") if `with_year`.
/// Persian's is the Solar Hijri date ("15 مهر").
pub fn formatDate(buf: []u8, day_in: u32, month_in: u32, year_in: u32, with_year: bool) []const u8 {
    var day = day_in;
    var month = month_in;
    var year = year_in;
    if (current.family() == .persian) {
        const d = solarHijri(year, month, day);
        day = d.day;
        month = d.month;
        year = d.year;
    }
    // Thailand counts years from the Buddha's death (the Buddhist Era).
    if (current.family() == .thai) year += buddhist_era;
    const m = calendar().months[@min(month, 12) -| 1];
    const y: ?u32 = if (with_year) year else null;
    return (switch (current.family()) {
        .chinese, .japanese => if (y) |yy| std.fmt.bufPrint(buf, "{d}年{d}月{d}日", .{ yy, month, day }) else std.fmt.bufPrint(buf, "{d}月{d}日", .{ month, day }),
        .korean => if (y) |yy| std.fmt.bufPrint(buf, "{d}년 {d}월 {d}일", .{ yy, month, day }) else std.fmt.bufPrint(buf, "{d}월 {d}일", .{ month, day }),
        .german => if (y) |yy| std.fmt.bufPrint(buf, "{d}. {s} {d}", .{ day, m, yy }) else std.fmt.bufPrint(buf, "{d}. {s}", .{ day, m }),
        .portuguese => if (y) |yy| std.fmt.bufPrint(buf, "{d} de {s} de {d}", .{ day, m, yy }) else std.fmt.bufPrint(buf, "{d} de {s}", .{ day, m }),
        .vietnamese => if (y) |yy| std.fmt.bufPrint(buf, "{d} {s}, {d}", .{ day, m, yy }) else std.fmt.bufPrint(buf, "{d} {s}", .{ day, m }),
        else => if (current.monthFirst())
            (if (y) |yy| std.fmt.bufPrint(buf, "{s} {d}, {d}", .{ m, day, yy }) else std.fmt.bufPrint(buf, "{s} {d}", .{ m, day }))
        else if (y) |yy| std.fmt.bufPrint(buf, "{d} {s} {d}", .{ day, m, yy }) else std.fmt.bufPrint(buf, "{d} {s}", .{ day, m }),
    }) catch "";
}

/// A date in full: "7 October 2026", "October 7, 2026", "7 de octubre de
/// 2026", "7 octobre 2026", "7. Oktober 2026", "2026年10月7日" or Thailand's
/// "7 ตุลาคม พ.ศ. 2569" (its years the Buddhist Era's).
pub fn formatLongDate(buf: []u8, day_in: u32, month_in: u32, year_in: u32) []const u8 {
    var day = day_in;
    var month = month_in;
    var year = year_in;
    if (current.family() == .persian) {
        const d = solarHijri(year, month, day);
        day = d.day;
        month = d.month;
        year = d.year;
    }
    // Thailand counts years from the Buddha's death (the Buddhist Era).
    if (current.family() == .thai) year += buddhist_era;
    const m = calendar().months_long[@min(month, 12) -| 1];
    return (switch (current.family()) {
        .russian => std.fmt.bufPrint(buf, "{d} {s} {d} г.", .{ day, m, year }),
        .ukrainian => std.fmt.bufPrint(buf, "{d} {s} {d} р.", .{ day, m, year }),
        .vietnamese => std.fmt.bufPrint(buf, "{d} {s}, {d}", .{ day, m, year }),
        .chinese, .japanese => std.fmt.bufPrint(buf, "{d}年{d}月{d}日", .{ year, month, day }),
        .korean => std.fmt.bufPrint(buf, "{d}년 {d}월 {d}일", .{ year, month, day }),
        .spanish, .portuguese => std.fmt.bufPrint(buf, "{d} de {s} de {d}", .{ day, m, year }),
        .german => std.fmt.bufPrint(buf, "{d}. {s} {d}", .{ day, m, year }),
        .thai => std.fmt.bufPrint(buf, "{d} {s} พ.ศ. {d}", .{ day, m, year }),
        else => if (current.monthFirst()) std.fmt.bufPrint(buf, "{s} {d}, {d}", .{ m, day, year }) else std.fmt.bufPrint(buf, "{d} {s} {d}", .{ day, m, year }),
    }) catch "";
}

/// How many years the Buddhist Era is ahead (2026 is 2569 in Thailand).
const buddhist_era = 543;

/// When something happened, against `now` (both in seconds since 1970, in
/// UTC, the only time the system has): "Today, 10:32", "Yesterday, 6:05
/// PM", "7 Oct" this year, else "7 Oct 2025" (in the current language's
/// ways: "Hoy, 10:32", "今天 10:32").
pub fn formatWhen(buf: []u8, secs: i64, now: i64) []const u8 {
    if (secs <= 0) return "";
    const day_secs = std.time.s_per_day;
    const day = @divFloor(secs, day_secs);
    const today = @divFloor(now, day_secs);
    const in_day: u32 = @intCast(@mod(secs, day_secs));
    if (day == today or day == today - 1) {
        var clock_buf: [16]u8 = undefined;
        const clock = formatClock(&clock_buf, in_day / 3600, in_day / 60 % 60);
        const word = if (day == today) calendar().today else calendar().yesterday;
        if (current.family() == .chinese or current.family() == .japanese or current.family() == .korean or current.family() == .thai) return std.fmt.bufPrint(buf, "{s} {s}", .{ word, clock }) catch "";
        if (current.rightToLeft()) return std.fmt.bufPrint(buf, "{s}، {s}", .{ word, clock }) catch "";
        return std.fmt.bufPrint(buf, "{s}, {s}", .{ word, clock }) catch "";
    }
    const date = (std.time.epoch.EpochDay{ .day = @intCast(day) }).calculateYearDay();
    const md = date.calculateMonthDay();
    const now_date = (std.time.epoch.EpochDay{ .day = @intCast(@max(today, 0)) }).calculateYearDay();
    var this_year: u32 = now_date.year;
    var year: u32 = date.year;
    if (current.family() == .persian) {
        // the year it is in Iran's calendar
        const now_md = now_date.calculateMonthDay();
        this_year = solarHijri(now_date.year, @intFromEnum(now_md.month), now_md.day_index + 1).year;
        year = solarHijri(date.year, @intFromEnum(md.month), md.day_index + 1).year;
    }
    return formatDate(buf, md.day_index + 1, @intFromEnum(md.month), date.year, year != this_year);
}

/// A temperature, given in Celsius: "48.3 °C", or "118.9 °F".
pub fn formatTemperature(buf: []u8, celsius: f32) []const u8 {
    if (current.fahrenheit()) return std.fmt.bufPrint(buf, "{d:.1} °F", .{celsius * 9 / 5 + 32}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1} °C", .{celsius}) catch "";
}

// --- Tests -------------------------------------------------------------------------

const testing = std.testing;

test {
    _ = timezone;
}

test "each language's likely keyboards: its own first, none twice" {
    for (std.enums.values(Language)) |l| {
        const ks = l.keyboards();
        try std.testing.expectEqual(l.keyboard(), ks[0]);
        for (ks, 0..) |k, i| try std.testing.expectEqual(@as(usize, 1), std.mem.count(Keyboard, ks[0 .. i + 1], &.{k}) + std.mem.count(Keyboard, ks[i + 1 ..], &.{k}));
    }
}

test "every language is in by_speakers once, and says hello" {
    for (std.enums.values(Language)) |l| {
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(Language, &Language.by_speakers, &.{l}));
        try std.testing.expect(l.hello().len > 0);
    }
}

test "keyboards" {
    // US.
    try testing.expectEqual(@as(?u21, 'a'), Keyboard.us.char(30, false, false, false));
    try testing.expectEqual(@as(?u21, 'A'), Keyboard.us.char(30, true, false, false));
    try testing.expectEqual(@as(?u21, 'A'), Keyboard.us.char(30, false, true, false));
    try testing.expectEqual(@as(?u21, '1'), Keyboard.us.char(2, false, true, false));
    try testing.expectEqual(@as(?u21, '@'), Keyboard.us.char(3, true, false, false));
    try testing.expectEqual(@as(?u21, '#'), Keyboard.us.char(4, true, false, false));
    try testing.expectEqual(@as(?u21, '"'), Keyboard.us.char(40, true, false, false));
    try testing.expectEqual(@as(?u21, '\\'), Keyboard.us.char(43, false, false, false));
    try testing.expectEqual(@as(?u21, ' '), Keyboard.us.char(57, false, false, false));
    try testing.expectEqual(@as(?u21, null), Keyboard.us.char(1, false, false, false));
    try testing.expectEqual(@as(?u21, null), Keyboard.us.char(5, false, false, true));
    // Māori: AltGr and a vowel, it with a macron; with Shift or Caps Lock,
    // its capital.
    try testing.expectEqual(@as(?u21, 'ā'), Keyboard.mi.char(30, false, false, true));
    try testing.expectEqual(@as(?u21, 'Ā'), Keyboard.mi.char(30, true, false, true));
    try testing.expectEqual(@as(?u21, 'Ō'), Keyboard.mi.char(24, false, true, true));
    try testing.expectEqual(@as(?u21, 'ū'), Keyboard.mi.char(22, true, true, true));
    try testing.expectEqual(@as(?u21, 'w'), Keyboard.mi.char(17, false, false, false));
    try testing.expectEqual(@as(?u21, null), Keyboard.mi.char(17, false, false, true));
    // Samoan and Tongan: the ʻokina on the apostrophe key.
    try testing.expectEqual(@as(?u21, 'ʻ'), Keyboard.sm.char(40, false, false, false));
    try testing.expectEqual(@as(?u21, '\''), Keyboard.to.char(40, false, false, true));
    try testing.expectEqual(@as(?u21, 'Ē'), Keyboard.to.char(18, true, false, true));
    // UK.
    try testing.expectEqual(@as(?u21, '"'), Keyboard.gb.char(3, true, false, false));
    try testing.expectEqual(@as(?u21, '£'), Keyboard.gb.char(4, true, false, false));
    try testing.expectEqual(@as(?u21, '€'), Keyboard.gb.char(5, false, false, true));
    try testing.expectEqual(@as(?u21, '@'), Keyboard.gb.char(40, true, false, false));
    try testing.expectEqual(@as(?u21, '¬'), Keyboard.gb.char(41, true, false, false));
    try testing.expectEqual(@as(?u21, '#'), Keyboard.gb.char(43, false, false, false));
    try testing.expectEqual(@as(?u21, '~'), Keyboard.gb.char(43, true, false, false));
    try testing.expectEqual(@as(?u21, '\\'), Keyboard.gb.char(86, false, false, false));
    try testing.expectEqual(@as(?u21, 'q'), Keyboard.gb.char(16, false, false, false));
    // Spanish (Spain): ñ (Caps Lock too), AltGr+E and AltGr+2, and the
    // accents as dead keys.
    try testing.expectEqual(@as(?u21, 'ñ'), Keyboard.es.char(39, false, false, false));
    try testing.expectEqual(@as(?u21, 'Ñ'), Keyboard.es.char(39, false, true, false));
    try testing.expectEqual(@as(?u21, '€'), Keyboard.es.char(18, false, false, true));
    try testing.expectEqual(@as(?u21, '@'), Keyboard.es.char(3, false, false, true));
    try testing.expectEqual(@as(?u21, '¿'), Keyboard.es.char(13, true, false, false));
    try testing.expectEqual(@as(?u21, dead_acute), Keyboard.es.char(40, false, false, false));
    // Latin American: AltGr+Q.
    try testing.expectEqual(@as(?u21, '@'), Keyboard.latam.char(16, false, false, true));
    try testing.expectEqual(@as(?u21, dead_acute), Keyboard.latam.char(26, false, false, false));
    // French (AZERTY): é on 2 (1 with Shift), Caps Lock not turning ç
    // into 9, € on AltGr+E; German: ü, ß, € and @; Brazil: ç, dead ~.
    try testing.expectEqual(@as(?u21, 'é'), Keyboard.fr.char(3, false, false, false));
    try testing.expectEqual(@as(?u21, '2'), Keyboard.fr.char(3, true, false, false));
    try testing.expectEqual(@as(?u21, 'ç'), Keyboard.fr.char(10, false, true, false));
    try testing.expectEqual(@as(?u21, 'A'), Keyboard.fr.char(16, false, true, false));
    try testing.expectEqual(@as(?u21, '€'), Keyboard.fr.char(18, false, false, true));
    try testing.expectEqual(@as(?u21, 'Ü'), Keyboard.de.char(26, false, true, false));
    try testing.expectEqual(@as(?u21, 'ß'), Keyboard.de.char(12, false, false, false));
    try testing.expectEqual(@as(?u21, 'z'), Keyboard.de.char(21, false, false, false));
    try testing.expectEqual(@as(?u21, '@'), Keyboard.de.char(16, false, false, true));
    try testing.expectEqual(@as(?u21, 'Ç'), Keyboard.br.char(39, true, false, false));
    try testing.expectEqual(@as(?u21, dead_tilde), Keyboard.br.char(40, false, false, false));
    try testing.expectEqual(@as(?u21, '«'), Keyboard.pt.char(13, false, false, false));
    // Arabic: letters, and Shift's harakat.
    try testing.expectEqual(@as(?u21, 'ش'), Keyboard.ar.char(30, false, false, false));
    try testing.expectEqual(@as(?u21, 'ش'), Keyboard.ar.char(30, false, true, false));
    try testing.expectEqual(@as(?u21, 0x0650), Keyboard.ar.char(30, true, false, false));
    try testing.expectEqual(@as(?u21, 'ظ'), Keyboard.ar.char(53, false, false, false));
    // Numeric keypad.
    for ([_]u32{ 82, 79, 80, 81, 75, 76, 77, 71, 72, 73, 83, 78, 74, 55, 98, 117 }, "0123456789.+-*/=") |code, expected| {
        try testing.expectEqual(@as(?u21, expected), Keyboard.us.char(code, false, false, false));
        try testing.expectEqual(@as(?u21, expected), Keyboard.gb.char(code, false, false, false));
    }
}

test "dead keys: the accent on the next letter" {
    try testing.expectEqual(@as(?u21, 'é'), compose(dead_acute, 'e'));
    try testing.expectEqual(@as(?u21, 'Ú'), compose(dead_acute, 'U'));
    try testing.expectEqual(@as(?u21, 'ü'), compose(dead_diaeresis, 'u'));
    try testing.expectEqual(@as(?u21, 'à'), compose(dead_grave, 'a'));
    try testing.expectEqual(@as(?u21, 'ñ'), compose(dead_tilde, 'n'));
    try testing.expectEqual(@as(?u21, '´'), compose(dead_acute, ' '));
    try testing.expectEqual(@as(?u21, '^'), compose(dead_circumflex, dead_circumflex));
    try testing.expect(compose(dead_acute, 'x') == null);
    try testing.expect(isDead(dead_tilde) and !isDead('a'));
}

test "settings, kept as text" {
    var buf: [64]u8 = undefined;
    const s: Settings = .{ .language = .en_nz, .keyboard = .gb, .timezone = TimeZone.fromName("Pacific/Auckland").? };
    try testing.expectEqualStrings("language en-NZ\nkeyboard gb\ntimezone Pacific/Auckland\n", s.write(&buf));
    try testing.expectEqual(s, Settings.parse(s.write(&buf)));
    try testing.expectEqual(Settings{}, Settings.parse("language xx-XX\nkeyboard dvorak\nnonsense\n"));
    try testing.expectEqual(Language.en_ca, Settings.parse("language en-ca").language);
    try testing.expectEqual(Settings{}, loadFrom("/nonexistent/locale"));
}

test "dates, times and temperatures, in each language" {
    defer current = .en_gb;
    var buf: [32]u8 = undefined;
    // 2026-10-07 10:32 UTC.
    const now = 1791331200 + 10 * 3600 + 32 * 60;
    current = .en_gb;
    try testing.expectEqualStrings("Today, 10:32", formatWhen(&buf, now, now));
    try testing.expectEqualStrings("Yesterday, 18:05", formatWhen(&buf, 1791331200 - 6 * 3600 + 5 * 60, now));
    try testing.expectEqualStrings("1 Jan", formatWhen(&buf, 1767225600, now));
    try testing.expectEqualStrings("31 Dec 2025", formatWhen(&buf, 1767225600 - 60, now));
    try testing.expectEqualStrings("48.3 °C", formatTemperature(&buf, 48.3));
    try testing.expectEqualStrings("colour", text("colour"));
    try testing.expectEqualStrings("7 October 2026", formatLongDate(&buf, 7, 10, 2026));
    current = .en_us;
    try testing.expectEqualStrings("Today, 10:32 AM", formatWhen(&buf, now, now));
    try testing.expectEqualStrings("Yesterday, 6:05 PM", formatWhen(&buf, 1791331200 - 6 * 3600 + 5 * 60, now));
    try testing.expectEqualStrings("Today, 12:00 AM", formatWhen(&buf, 1791331200, now));
    try testing.expectEqualStrings("Jan 1", formatWhen(&buf, 1767225600, now));
    try testing.expectEqualStrings("Dec 31, 2025", formatWhen(&buf, 1767225600 - 60, now));
    try testing.expectEqualStrings("October 7, 2026", formatLongDate(&buf, 7, 10, 2026));
    try testing.expectEqualStrings("118.9 °F", formatTemperature(&buf, 48.3));
    try testing.expectEqualStrings("color", text("colour"));
    current = .en_nz;
    try testing.expectEqualStrings("Yesterday, 6:05 pm", formatWhen(&buf, 1791331200 - 6 * 3600 + 5 * 60, now));
    try testing.expectEqualStrings("7 Oct", formatDate(&buf, 7, 10, 2026, false));
    current = .en_ca;
    try testing.expectEqualStrings("Oct 7", formatDate(&buf, 7, 10, 2026, false));
    try testing.expectEqualStrings("colour", text("colour"));
    try testing.expectEqualStrings("", formatWhen(&buf, 0, now));
    // Spanish: 24 hours in Spain, a. m. and p. m. in Mexico.
    current = .es_es;
    try testing.expectEqualStrings("Hoy, 10:32", formatWhen(&buf, now, now));
    try testing.expectEqualStrings("Ayer, 18:05", formatWhen(&buf, 1791331200 - 6 * 3600 + 5 * 60, now));
    try testing.expectEqualStrings("31 dic 2025", formatWhen(&buf, 1767225600 - 60, now));
    try testing.expectEqualStrings("7 de octubre de 2026", formatLongDate(&buf, 7, 10, 2026));
    try testing.expectEqualStrings("miércoles", weekdayName(3));
    current = .es_mx;
    try testing.expectEqualStrings("Ayer, 6:05 p. m.", formatWhen(&buf, 1791331200 - 6 * 3600 + 5 * 60, now));
    try testing.expectEqualStrings("48.3 °C", formatTemperature(&buf, 48.3));
    current = .es_us;
    try testing.expectEqualStrings("118.9 °F", formatTemperature(&buf, 48.3));
    // Chinese.
    current = .zh_cn;
    try testing.expectEqualStrings("今天 10:32", formatWhen(&buf, now, now));
    try testing.expectEqualStrings("2025年12月31日", formatWhen(&buf, 1767225600 - 60, now));
    try testing.expectEqualStrings("2026年10月7日", formatLongDate(&buf, 7, 10, 2026));
    var full: [64]u8 = undefined;
    try testing.expectEqualStrings("2026年10月7日 星期三", formatFullDate(&full, 3, 7, 10, 2026));
    try testing.expectEqualStrings("设置", text("Settings"));
    try testing.expectEqualStrings("今天还剩 5 分钟", bufPrint(&full, "{d} minute{s} left today", .{ 5, plural(5) }));
    // French, German and Portuguese.
    current = .fr_fr;
    try testing.expectEqualStrings("Hier, 18:05", formatWhen(&buf, 1791331200 - 6 * 3600 + 5 * 60, now));
    try testing.expectEqualStrings("mercredi 7 octobre 2026", formatFullDate(&full, 3, 7, 10, 2026));
    try testing.expectEqualStrings("Encore 5 minutes aujourd’hui", bufPrint(&full, "{d} minute{s} left today", .{ 5, plural(5) }));
    current = .de_de;
    try testing.expectEqualStrings("Mittwoch, 7. Oktober 2026", formatFullDate(&full, 3, 7, 10, 2026));
    try testing.expectEqualStrings("31. Dez. 2025", formatWhen(&buf, 1767225600 - 60, now));
    try testing.expectEqualStrings("Heute noch 5 Min.", bufPrint(&full, "{d} minute{s} left today", .{ 5, plural(5) }));
    current = .pt_br;
    try testing.expectEqualStrings("quarta-feira, 7 de outubro de 2026", formatFullDate(&full, 3, 7, 10, 2026));
    try testing.expectEqualStrings("Configurações", text("Settings"));
    current = .pt_pt;
    try testing.expectEqualStrings("Definições", text("Settings"));
    // Portugal's own words, and Brazil's where it has none.
    try testing.expectEqualStrings("Aparência", text("Appearance"));
    // Japanese.
    current = .ja_jp;
    try testing.expectEqualStrings("昨日 18:05", formatWhen(&buf, 1791331200 - 6 * 3600 + 5 * 60, now));
    try testing.expectEqualStrings("2026年10月7日 水曜日", formatFullDate(&full, 3, 7, 10, 2026));
    try testing.expectEqualStrings("今日はあと 5 分", bufPrint(&full, "{d} minute{s} left today", .{ 5, plural(5) }));
    try testing.expectEqualStrings("設定", text("Settings"));
    // Arabic.
    current = .ar_eg;
    try testing.expectEqualStrings("أمس، 6:05 م", formatWhen(&buf, 1791331200 - 6 * 3600 + 5 * 60, now));
    try testing.expectEqualStrings("الأربعاء، 7 أكتوبر 2026", formatFullDate(&full, 3, 7, 10, 2026));
    try testing.expectEqualStrings("الإعدادات", text("Settings"));
    try testing.expect(current.rightToLeft() and !Language.ja_jp.rightToLeft());
}

test "languages" {
    try testing.expectEqual(Language.en_gb, Language.fromCode("en-GB").?);
    try testing.expect(Language.fromCode("xx-XX") == null);
    try testing.expectEqual(Language.fr_ca, Language.fromCode("fr-CA").?);
    try testing.expectEqual(Keyboard.gb, Language.en_gb.keyboard());
    try testing.expectEqual(Keyboard.us, Language.en_au.keyboard());
    try testing.expectEqual(Language.es_mx, Language.fromCode("es-MX").?);
    try testing.expectEqual(Keyboard.es, Language.es_es.keyboard());
    try testing.expectEqual(Keyboard.latam, Language.es_ar.keyboard());
    try testing.expectEqualStrings("America/Bogota", Language.es_co.timeZone().name());
    try testing.expect(Language.es_pe.spanish() and !Language.en_gb.spanish());
    try testing.expectEqual(Language.mi_nz, Language.fromCode("mi-NZ").?);
    try testing.expectEqual(Keyboard.mi, Language.mi_nz.keyboard());
    try testing.expectEqualStrings("Pacific/Auckland", Language.mi_nz.timeZone().name());
}

test "Samoan and Tongan: their words, months and days" {
    defer current = .en_gb;
    var buf: [48]u8 = undefined;
    current = .sm_ws;
    try testing.expectEqualStrings("Faatulagaga", text("Settings"));
    try testing.expectEqualStrings("Aso Lulu, 7 Oketopa 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    current = .to_to;
    try testing.expectEqualStrings("Ngaahi Fokotuʻutuʻu", text("Settings"));
    try testing.expectEqualStrings("Pulelulu, 7 ʻOkatopa 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("Pacific/Tongatapu", Language.to_to.timeZone().name());
}

test "India's languages and Urdu: their words, months, days and keyboards" {
    defer current = .en_gb;
    var buf: [96]u8 = undefined;
    current = .hi_in;
    try testing.expectEqualStrings("सेटिंग्स", text("Settings"));
    try testing.expectEqualStrings("बुधवार, 7 अक्तूबर 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("आज 5 मिनट बाकी", bufPrint(&buf, "{d} minute{s} left today", .{ 5, plural(5) }));
    try testing.expectEqualStrings("6:05 pm", formatClock(&buf, 18, 5));
    current = .mr_in;
    try testing.expectEqualStrings("बुधवार, 7 ऑक्टोबर 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    current = .bn_bd;
    try testing.expectEqualStrings("সেটিংস", text("Settings"));
    try testing.expectEqualStrings("Asia/Dhaka", Language.bn_bd.timeZone().name());
    try testing.expectEqualStrings("Asia/Kolkata", Language.bn_in.timeZone().name());
    current = .te_in;
    try testing.expectEqualStrings("బుధవారం, 7 అక్టోబర్ 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    current = .ta_in;
    try testing.expectEqualStrings("அமைப்புகள்", text("Settings"));
    // Urdu, right to left as Arabic is.
    current = .ur_pk;
    try testing.expectEqualStrings("ترتیبات", text("Settings"));
    try testing.expectEqualStrings("بدھ، 7 اکتوبر 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expect(current.rightToLeft() and !Language.hi_in.rightToLeft());
    // InScript: the letters, Western digits (AltGr, the script's), and
    // AltGr with the space bar a zero-width non-joiner.
    try testing.expectEqual(@as(?u21, 'क'), Keyboard.deva.char(37, false, false, false));
    try testing.expectEqual(@as(?u21, 'ख'), Keyboard.deva.char(37, true, false, false));
    try testing.expectEqual(@as(?u21, 0x094D), Keyboard.deva.char(32, false, false, false));
    try testing.expectEqual(@as(?u21, '1'), Keyboard.deva.char(2, false, false, false));
    try testing.expectEqual(@as(?u21, '१'), Keyboard.deva.char(2, false, false, true));
    try testing.expectEqual(@as(?u21, 0x200C), Keyboard.deva.char(57, false, false, true));
    try testing.expectEqual(@as(?u21, 'ক'), Keyboard.bn.char(37, false, false, false));
    try testing.expectEqual(@as(?u21, 'క'), Keyboard.te.char(37, false, false, false));
    try testing.expectEqual(@as(?u21, 'க'), Keyboard.ta.char(37, false, false, false));
    try testing.expectEqual(@as(?u21, 'ک'), Keyboard.ur.char(37, false, false, false));
    try testing.expectEqual(Keyboard.deva, Language.mr_in.keyboard());
}

test "Russian, Ukrainian, Turkish, Vietnamese, Indonesian, Italian and Persian" {
    defer current = .en_gb;
    var buf: [96]u8 = undefined;
    current = .ru_ru;
    try testing.expectEqualStrings("Настройки", text("Settings"));
    try testing.expectEqualStrings("среда, 7 октября 2026 г.", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("Сегодня осталось 5 мин", bufPrint(&buf, "{d} minute{s} left today", .{ 5, plural(5) }));
    try testing.expectEqualStrings("18:05", formatClock(&buf, 18, 5));
    current = .uk_ua;
    try testing.expectEqualStrings("середа, 7 жовтня 2026 р.", formatFullDate(&buf, 3, 7, 10, 2026));
    current = .tr_tr;
    try testing.expectEqualStrings("7 Ekim 2026 Çarşamba", formatFullDate(&buf, 3, 7, 10, 2026));
    current = .vi_vn;
    try testing.expectEqualStrings("Thứ Tư, 7 tháng 10, 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    current = .id_id;
    try testing.expectEqualStrings("Rabu, 7 Oktober 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    current = .it_it;
    try testing.expectEqualStrings("mercoledì 7 ottobre 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("2 h e 5 min", bufPrint(&buf, "{d} hour{s} and {d} minute{s}", .{ 2, plural(2), 5, plural(5) }));
    // Persian: right to left, and in Iran's calendar (7 October 2026 is
    // 15 Mehr 1405).
    current = .fa_ir;
    try testing.expect(current.rightToLeft());
    try testing.expectEqualStrings("چهارشنبه 15 مهر 1405", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("15 مهر", formatDate(&buf, 7, 10, 2026, false));
}

test "the language packs a language and keyboard want, each once" {
    const none = (Settings{ .language = .en_gb, .keyboard = .gb }).languagePacks();
    try testing.expectEqual(@as(usize, 0), none.len);
    const ja = (Settings{ .language = .ja_jp, .keyboard = .romaji }).languagePacks();
    try testing.expectEqual(@as(usize, 1), ja.len);
    try testing.expectEqualStrings("ja", ja.slice()[0]);
    // Russian's speech, and Chinese characters for pinyin's candidates
    const both = (Settings{ .language = .ru_ru, .keyboard = .pinyin }).languagePacks();
    try testing.expectEqual(@as(usize, 2), both.len);
    try testing.expectEqualStrings("ru", both.slice()[0]);
    try testing.expectEqualStrings("zh", both.slice()[1]);
}

test "Punjabi and Gujarati: their words, dates and InScript keyboards" {
    defer current = .en_gb;
    var buf: [96]u8 = undefined;
    current = .pa_in;
    try testing.expectEqualStrings("ਸੈਟਿੰਗਾਂ", text("Settings"));
    try testing.expectEqualStrings("ਬੁੱਧਵਾਰ, 7 ਅਕਤੂਬਰ 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("Asia/Kolkata", Language.pa_in.timeZone().name());
    current = .gu_in;
    try testing.expectEqualStrings("સેટિંગ્સ", text("Settings"));
    try testing.expectEqualStrings("બુધવાર, 7 ઑક્ટોબર 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    // Western digits, AltGr the script's; Gurmukhi's addak on Shift and 3
    try testing.expectEqual(@as(?u21, 'ਕ'), Keyboard.pa.char(37, false, false, false));
    try testing.expectEqual(@as(?u21, '1'), Keyboard.pa.char(2, false, false, false));
    try testing.expectEqual(@as(?u21, '੧'), Keyboard.pa.char(2, false, false, true));
    try testing.expectEqual(@as(?u21, 0x0A71), Keyboard.pa.char(4, true, false, false));
    try testing.expectEqual(@as(?u21, '-'), Keyboard.pa.char(12, false, false, false));
    try testing.expectEqual(@as(?u21, 'ક'), Keyboard.gu.char(37, false, false, false));
    try testing.expectEqual(@as(?u21, '૧'), Keyboard.gu.char(2, false, false, true));
    try testing.expectEqual(Keyboard.gu, Language.gu_in.keyboard());
}

test "Thai: its words, Buddhist Era dates and Kedmanee keyboard" {
    defer current = .en_gb;
    var buf: [96]u8 = undefined;
    current = .th_th;
    try testing.expectEqualStrings("การ\u{200b}ตั้งค่า", text("Settings"));
    try testing.expectEqualStrings("วันพุธที่ 7 ตุลาคม พ.ศ. 2569", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("7 ต.ค. 2569", formatDate(&buf, 7, 10, 2026, true));
    try testing.expectEqualStrings("18:05", formatClock(&buf, 18, 5));
    try testing.expectEqualStrings("Asia/Bangkok", Language.th_th.timeZone().name());
    try testing.expectEqual(Keyboard.th, Language.th_th.keyboard());
    try testing.expectEqual(@as(?u21, 'ก'), Keyboard.th.char(32, false, false, false));
    try testing.expectEqual(@as(?u21, 0x0E48), Keyboard.th.char(36, false, false, false));
    try testing.expectEqual(@as(?u21, 0x200B), Keyboard.th.char(57, false, false, true));
}

test "Kannada, Malayalam and Odia: their words, dates and InScript keyboards" {
    defer current = .en_gb;
    var buf: [96]u8 = undefined;
    current = .kn_in;
    try testing.expectEqualStrings("ಸೆಟ್ಟಿಂಗ್‌ಗಳು", text("Settings"));
    try testing.expectEqualStrings("ಬುಧವಾರ, 7 ಅಕ್ಟೋಬರ್ 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    current = .ml_in;
    try testing.expectEqualStrings("ക്രമീകരണങ്ങൾ", text("Settings"));
    try testing.expectEqualStrings("ബുധനാഴ്‌ച, 7 ഒക്‌ടോബർ 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    current = .or_in;
    try testing.expectEqualStrings("ସେଟିଂସ", text("Settings"));
    try testing.expectEqualStrings("ବୁଧବାର, 7 ଅକ୍ଟୋବର 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("Asia/Kolkata", Language.or_in.timeZone().name());
    // Western digits, AltGr the script's; the minus key back, its visarga
    // on Shift
    try testing.expectEqual(@as(?u21, 'ಕ'), Keyboard.kn.char(37, false, false, false));
    try testing.expectEqual(@as(?u21, '೧'), Keyboard.kn.char(2, false, false, true));
    try testing.expectEqual(@as(?u21, '-'), Keyboard.kn.char(12, false, false, false));
    try testing.expectEqual(@as(?u21, 0x0C83), Keyboard.kn.char(12, true, false, false));
    try testing.expectEqual(@as(?u21, 'ക'), Keyboard.ml.char(37, false, false, false));
    try testing.expectEqual(@as(?u21, '1'), Keyboard.ml.char(2, false, false, false));
    try testing.expectEqual(@as(?u21, 'କ'), Keyboard.@"or".char(37, false, false, false));
    try testing.expectEqual(Keyboard.@"or", Language.or_in.keyboard());
}

test "Korean: its words, dates, clock and 2-set keyboard" {
    defer current = .en_gb;
    var buf: [96]u8 = undefined;
    current = .ko_kr;
    try testing.expectEqualStrings("설정", text("Settings"));
    try testing.expectEqualStrings("2026년 10월 7일 수요일", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("10월 7일", formatDate(&buf, 7, 10, 2026, false));
    try testing.expectEqualStrings("오후 6:05", formatClock(&buf, 18, 5));
    try testing.expectEqualStrings("오전 9:30", formatClock(&buf, 9, 30));
    try testing.expectEqualStrings("Asia/Seoul", Language.ko_kr.timeZone().name());
    // Hangul's letters on the US keyboard's letter keys; Shift doubles
    try testing.expectEqual(@as(?u21, 'ㄱ'), Keyboard.ko.char(19, false, false, false));
    try testing.expectEqual(@as(?u21, 'ㄲ'), Keyboard.ko.char(19, true, false, false));
    try testing.expectEqual(@as(?u21, 'ㅏ'), Keyboard.ko.char(37, false, false, false));
    try testing.expectEqual(@as(?u21, 'ㅏ'), Keyboard.ko.char(37, true, false, false));
    try testing.expectEqualStrings("ko", Keyboard.ko.languagePack().?);
    try testing.expectEqualStrings("ko", Language.ko_kr.languagePack().?);
}

test "Swahili, Polish, Malay, Dutch and Romanian: words, dates, clocks and keyboards" {
    defer current = .en_gb;
    var buf: [96]u8 = undefined;
    current = .sw_tz;
    try testing.expectEqualStrings("Mipangilio", text("Settings"));
    try testing.expectEqualStrings("Jumatano, 7 Oktoba 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("Zimebaki dakika 5 leo", bufPrint(&buf, "{d} minute{s} left today", .{ 5, plural(5) }));
    try testing.expectEqualStrings("Africa/Dar_es_Salaam", Language.sw_tz.timeZone().name());
    current = .pl_pl;
    try testing.expectEqualStrings("Ustawienia", text("Settings"));
    try testing.expectEqualStrings("środa, 7 października 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("2 godz. i 5 min", bufPrint(&buf, "{d} hour{s} and {d} minute{s}", .{ 2, plural(2), 5, plural(5) }));
    current = .ms_my;
    try testing.expectEqualStrings("Tetapan", text("Settings"));
    try testing.expectEqualStrings("Rabu, 7 Oktober 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("6:05 PTG", formatClock(&buf, 18, 5));
    try testing.expectEqualStrings("9:30 PG", formatClock(&buf, 9, 30));
    current = .nl_nl;
    try testing.expectEqualStrings("Instellingen", text("Settings"));
    try testing.expectEqualStrings("woensdag 7 oktober 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("7 okt", formatDate(&buf, 7, 10, 2026, false));
    current = .ro_ro;
    try testing.expectEqualStrings("Setări", text("Settings"));
    try testing.expectEqualStrings("miercuri, 7 octombrie 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("18:05", formatClock(&buf, 18, 5));

    // Polish: AltGr types its letters, with Shift their capitals
    try testing.expectEqual(Keyboard.pl, Language.pl_pl.keyboard());
    try testing.expectEqual(@as(?u21, 'ą'), Keyboard.pl.char(30, false, false, true));
    try testing.expectEqual(@as(?u21, 'Ą'), Keyboard.pl.char(30, true, false, true));
    try testing.expectEqual(@as(?u21, 'ł'), Keyboard.pl.char(38, false, false, true));
    try testing.expectEqual(@as(?u21, 'ź'), Keyboard.pl.char(45, false, false, true));
    try testing.expectEqual(@as(?u21, 'ż'), Keyboard.pl.char(44, false, false, true));
    // Romanian: ș and ț where the US keyboard has ; and ', Caps Lock
    // giving their capitals
    try testing.expectEqual(@as(?u21, 'ș'), Keyboard.ro.char(39, false, false, false));
    try testing.expectEqual(@as(?u21, 'Ș'), Keyboard.ro.char(39, false, true, false));
    try testing.expectEqual(@as(?u21, 'Ț'), Keyboard.ro.char(40, true, false, false));
    try testing.expectEqual(@as(?u21, ';'), Keyboard.ro.char(39, false, false, true));
    try testing.expectEqual(@as(?u21, 'ă'), Keyboard.ro.char(26, false, false, false));
    try testing.expectEqual(@as(?u21, '„'), Keyboard.ro.char(41, false, false, false));
    // US international: AltGr types é and ë, and the accents as dead keys
    try testing.expectEqual(Keyboard.us_intl, Language.nl_nl.keyboard());
    try testing.expectEqual(@as(?u21, 'é'), Keyboard.us_intl.char(18, false, false, true));
    try testing.expectEqual(@as(?u21, 'Ë'), Keyboard.us_intl.char(19, true, false, true));
    try testing.expectEqual(@as(?u21, '\''), Keyboard.us_intl.char(40, false, false, false));
    try testing.expectEqual(@as(?u21, dead_acute), Keyboard.us_intl.char(40, false, false, true));
    try testing.expectEqual(@as(?u21, 'è'), compose(Keyboard.us_intl.char(41, false, false, true).?, 'e'));
}

test "Traditional Chinese and Nepali: words, dates, clocks and keyboards" {
    defer current = .en_gb;
    var buf: [96]u8 = undefined;
    current = .zh_tw;
    try testing.expectEqualStrings("設定", text("Settings"));
    try testing.expectEqualStrings("軟體", text("Software"));
    try testing.expectEqualStrings("2026年10月7日 星期三", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("下午6:05", formatClock(&buf, 18, 5));
    try testing.expectEqualStrings("上午9:30", formatClock(&buf, 9, 30));
    try testing.expectEqualStrings("Asia/Taipei", Language.zh_tw.timeZone().name());
    try testing.expectEqualStrings("zh", Language.zh_tw.languagePack().?);
    current = .ne_np;
    try testing.expectEqualStrings("सेटिङहरू", text("Settings"));
    try testing.expectEqualStrings("बुधबार, 7 अक्टोबर 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("आज 5 मिनेट बाँकी", bufPrint(&buf, "{d} minute{s} left today", .{ 5, plural(5) }));
    try testing.expectEqualStrings("6:05 PM", formatClock(&buf, 18, 5));
    try testing.expectEqualStrings("Asia/Kathmandu", Language.ne_np.timeZone().name());

    // Zhuyin: its keys type Bopomofo and tone marks, Shift , and . the
    // punctuation
    try testing.expectEqual(Keyboard.zhuyin, Language.zh_tw.keyboard());
    try testing.expectEqual(@as(?u21, 'ㄅ'), Keyboard.zhuyin.char(2, false, false, false));
    try testing.expectEqual(@as(?u21, 'ˇ'), Keyboard.zhuyin.char(4, false, false, false));
    try testing.expectEqual(@as(?u21, 'ㄆ'), Keyboard.zhuyin.char(16, false, false, false));
    try testing.expectEqual(@as(?u21, 'ㄥ'), Keyboard.zhuyin.char(53, false, false, false));
    try testing.expectEqual(@as(?u21, ','), Keyboard.zhuyin.char(51, true, false, false));
    try testing.expectEqualStrings("zh", Keyboard.zhuyin.languagePack().?);
    // Nepali: क on K, Western digits (AltGr, Nepali's)
    try testing.expectEqual(Keyboard.np, Language.ne_np.keyboard());
    try testing.expectEqual(@as(?u21, 'क'), Keyboard.np.char(37, false, false, false));
    try testing.expectEqual(@as(?u21, 'ख'), Keyboard.np.char(37, true, false, false));
    try testing.expectEqual(@as(?u21, '5'), Keyboard.np.char(6, false, false, false));
    try testing.expectEqual(@as(?u21, '५'), Keyboard.np.char(6, false, false, true));
}

test "the Solar Hijri calendar" {
    const nowruz = solarHijri(2025, 3, 21);
    try testing.expectEqual(@as(u32, 1404), nowruz.year);
    try testing.expectEqual(@as(u32, 1), nowruz.month);
    try testing.expectEqual(@as(u32, 1), nowruz.day);
    const before = solarHijri(2026, 3, 20);
    try testing.expectEqual(@as(u32, 1404), before.year);
    try testing.expectEqual(@as(u32, 12), before.month);
    try testing.expectEqual(@as(u32, 29), before.day);
    // a leap year's Nowruz, a day earlier
    try testing.expectEqual(@as(u32, 1), solarHijri(2024, 3, 20).day);
    try testing.expectEqual(@as(u32, 11), solarHijri(2000, 1, 1).day);
}

test "the new keyboards: Cyrillic, Turkish's i, Vietnamese's tones" {
    try testing.expectEqual(@as(?u21, 'ф'), Keyboard.ru.char(30, false, false, false));
    try testing.expectEqual(@as(?u21, 'Ф'), Keyboard.ru.char(30, false, true, false));
    try testing.expectEqual(@as(?u21, 'ё'), Keyboard.ru.char(41, false, false, false));
    try testing.expectEqual(@as(?u21, 'Ё'), Keyboard.ru.char(41, false, true, false));
    try testing.expectEqual(@as(?u21, 'і'), Keyboard.ua.char(31, false, false, false));
    try testing.expectEqual(@as(?u21, 'Ґ'), Keyboard.ua.char(43, true, false, false));
    // Turkish: ı's capital is I, i's is İ, with Shift and with Caps Lock
    try testing.expectEqual(@as(?u21, 'ı'), Keyboard.tr.char(23, false, false, false));
    try testing.expectEqual(@as(?u21, 'I'), Keyboard.tr.char(23, false, true, false));
    try testing.expectEqual(@as(?u21, 'İ'), Keyboard.tr.char(40, true, false, false));
    try testing.expectEqual(@as(?u21, 'İ'), Keyboard.tr.char(40, false, true, false));
    try testing.expectEqual(@as(?u21, 'ğ'), Keyboard.tr.char(26, false, false, false));
    // Vietnamese: ă on 1 (AltGr, the digit), the tones as dead keys
    try testing.expectEqual(@as(?u21, 'ă'), Keyboard.vn.char(2, false, false, false));
    try testing.expectEqual(@as(?u21, '1'), Keyboard.vn.char(2, false, false, true));
    try testing.expectEqual(@as(?u21, dead_hook), Keyboard.vn.char(7, false, false, false));
    try testing.expectEqual(@as(?u21, 'ở'), compose(dead_hook, 'ơ'));
    try testing.expectEqual(@as(?u21, 'Ặ'), compose(dead_belowdot, 'Ă'));
    try testing.expectEqual(@as(?u21, 'ế'), compose(dead_acute, 'ê'));
    try testing.expectEqual(@as(?u21, 'é'), compose(dead_acute, 'e'));
    try testing.expectEqual(@as(?u21, 'ò'), Keyboard.it.char(39, false, false, false));
    try testing.expectEqual(@as(?u21, 'ک'), Keyboard.ir.char(39, false, false, false));
    try testing.expectEqual(@as(?u21, '۱'), Keyboard.ir.char(2, false, false, true));
    try testing.expectEqual(Keyboard.us, Language.id_id.keyboard());
}

test "Māori: its words, months and days" {
    defer current = .en_gb;
    current = .mi_nz;
    var buf: [48]u8 = undefined;
    try testing.expectEqualStrings("Tautuhinga", text("Settings"));
    try testing.expectEqualStrings("5 meneti", bufPrint(&buf, "{d} minute{s}", .{ 5, plural(5) }));
    try testing.expectEqualStrings("7 Whiringa-ā-nuku 2026", formatLongDate(&buf, 7, 10, 2026));
    try testing.expectEqualStrings("Rāapa, 7 Whiringa-ā-nuku 2026", formatFullDate(&buf, 3, 7, 10, 2026));
    try testing.expectEqualStrings("6:05 pm", formatClock(&buf, 18, 5));
}

test "a count's word in Russian, and the day after \"on\"" {
    defer current = .en_gb;
    current = .ru_ru;
    try std.testing.expectEqualStrings("ядро", countWord(1, "core", "cores"));
    try std.testing.expectEqualStrings("ядра", countWord(2, "core", "cores"));
    try std.testing.expectEqualStrings("ядер", countWord(5, "core", "cores"));
    try std.testing.expectEqualStrings("ядер", countWord(11, "core", "cores"));
    try std.testing.expectEqualStrings("ядер", countWord(13, "core", "cores"));
    try std.testing.expectEqualStrings("ядро", countWord(21, "core", "cores"));
    try std.testing.expectEqualStrings("ядра", countWord(24, "core", "cores"));
    try std.testing.expectEqualStrings("субботу", weekdayOn(6));
    try std.testing.expectEqualStrings("суббота", weekdayName(6));
    current = .uk_ua;
    try std.testing.expectEqualStrings("ядро", countWord(21, "core", "cores"));
    try std.testing.expectEqualStrings("ядра", countWord(3, "core", "cores"));
    try std.testing.expectEqualStrings("ядер", countWord(12, "core", "cores"));
    try std.testing.expectEqualStrings("пʼятницю", weekdayOn(5));
    current = .en_gb;
    try std.testing.expectEqualStrings("core", countWord(1, "core", "cores"));
    try std.testing.expectEqualStrings("cores", countWord(4, "core", "cores"));
    try std.testing.expectEqualStrings("Saturday", weekdayOn(6));
}
