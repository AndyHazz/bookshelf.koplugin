-- bookshelf_i18n.lua
-- Translation loader for plugin-specific strings.
-- Returns a translation function that checks Bookshelf .po files first,
-- then delegates to KOReader's gettext. Does NOT modify the global gettext
-- module, avoiding potential interference with KOReader's own translations.
--
-- Usage:
--   local _ = require("lib/bookshelf_i18n").gettext
--
-- HOW TO ADD A LANGUAGE
--   1. Copy locale/bookshelf.pot -> locale/<lang>.po (e.g. locale/es.po)
--   2. Fill in the msgstr values.
--   3. Done -- no code changes needed.

local logger = require("logger")

-- This module lives in lib/, but the .po files live in the plugin root's
-- locale/ dir (one level up). Strip a trailing "lib/" so the locale path
-- resolves to the root whether the module is loaded from lib/ or the
-- root. Without this, parsePO opened a nonexistent lib/locale/<lang>.po,
-- translations stayed nil, and every string fell back to ko_gettext --
-- i.e. all plugin translations were silently dead from v2.0.0 onward.
local _dir = (debug.getinfo(1, "S").source:match("^@(.+/)") or "./")
local _base = (_dir:gsub("lib/$", ""))

-- A msgctxt entry is keyed as context .. "\4" .. msgid, gettext's own
-- convention, so it never overwrites the plain msgid's translation.
local CTX_SEP = "\4"
-- A plural entry's forms are kept flat (the bytecode cache keeps only flat
-- tables): msgid .. "\5" .. index for each msgstr[index], and the header's
-- Plural-Forms expression under PLURAL_KEY.
local PLURAL_SEP = "\5"
local PLURAL_KEY = "\6plural"

-- Minimal .po parser
local function parsePO(path)
    local f = io.open(path, "r")
    if not f then return nil end

    local map = {}
    local msgctxt, msgid, msgstr, in_ctx, in_id, in_str = nil, nil, nil, false, false, false
    local plural_id, forms, form_i, in_plural = nil, nil, nil, false

    local function flush()
        if msgid == "" and msgstr and not msgctxt then
            -- The header: only its Plural-Forms is wanted.
            local _np, expr = require("lib/bookshelf_plural").header(msgstr)
            if expr then map[PLURAL_KEY] = expr end
        elseif msgid and msgid ~= "" and forms then
            local key = msgctxt and (msgctxt .. CTX_SEP .. msgid) or msgid
            for i, s in pairs(forms) do
                if s ~= "" then map[key .. PLURAL_SEP .. i] = s end
            end
            if forms[0] and forms[0] ~= "" then map[key] = forms[0] end
        elseif msgid and msgstr and msgid ~= "" and msgstr ~= "" then
            map[msgctxt and (msgctxt .. CTX_SEP .. msgid) or msgid] = msgstr
        end
        msgctxt, msgid, msgstr, in_ctx, in_id, in_str = nil, nil, nil, false, false, false
        plural_id, forms, form_i, in_plural = nil, nil, nil, false
    end

    local function unescape(s)
        return s:gsub("\\n", "\n"):gsub("\\t", "\t"):gsub('\\"', '"'):gsub("\\\\", "\\")
    end

    for raw_line in f:lines() do
        local line = raw_line:match("^%s*(.-)%s*$")
        if line:match("^#") or line == "" then
            if line == "" then flush() end
        elseif line:match('^msgctxt%s+"') then
            flush()
            msgctxt = unescape(line:match('^msgctxt%s+"(.*)"') or "")
            in_ctx = true; in_id = false; in_str = false
        elseif line:match('^msgid%s+"') then
            if not msgctxt then flush() end
            msgid  = unescape(line:match('^msgid%s+"(.*)"') or "")
            in_id  = true; in_str = false; in_ctx = false
        elseif line:match('^msgid_plural%s+"') then
            plural_id = unescape(line:match('^msgid_plural%s+"(.*)"') or "")
            forms = forms or {}
            in_plural = true; in_id = false; in_str = false; in_ctx = false
        elseif line:match('^msgstr%[%d+%]%s+"') then
            form_i = tonumber(line:match('^msgstr%[(%d+)%]'))
            forms = forms or {}
            forms[form_i] = unescape(line:match('^msgstr%[%d+%]%s+"(.*)"') or "")
            in_str = true; in_id = false; in_ctx = false; in_plural = false
        elseif line:match('^msgstr%s+"') then
            msgstr = unescape(line:match('^msgstr%s+"(.*)"') or "")
            in_str = true; in_id  = false; in_ctx = false; form_i = nil
        elseif line:match('^"') then
            local cont = unescape(line:match('^"(.*)"') or "")
            if in_ctx and msgctxt then msgctxt = msgctxt .. cont end
            if in_id  and msgid  then msgid  = msgid  .. cont end
            if in_plural and plural_id then plural_id = plural_id .. cont end
            if in_str then
                if form_i and forms then forms[form_i] = (forms[form_i] or "") .. cont
                elseif msgstr then msgstr = msgstr .. cont end
            end
        end
    end
    flush()
    f:close()
    return map
end

local function detectLang()
    local lang = G_reader_settings and G_reader_settings:readSetting("language")
    if type(lang) == "string" and lang ~= "" then return lang end
    local lc = os.getenv("LANG") or os.getenv("LC_ALL") or os.getenv("LC_MESSAGES") or ""
    lang = lc:match("^([a-zA-Z_]+)")
    return lang or "en"
end

-- Build the translation function once at require time
local ok_ko, ko_gettext = pcall(require, "gettext")
if not ok_ko then ko_gettext = function(t) return t end end
local translations

local lang = detectLang()
if lang ~= "en" and lang ~= "en_US" then
    local function try(name)
        local path = _base .. "locale/" .. name .. ".po"
        -- Parsed once, then read back as bytecode (~140 ms a start on a PW3).
        local ok_bc, Bytecode = pcall(require, "lib/bookshelf_bytecode")
        local t = ok_bc and Bytecode.data(path, "po_" .. name, parsePO) or parsePO(path)
        if t and next(t) then
            local n = 0; for _k in pairs(t) do n = n + 1 end
            logger.dbg("bookshelf i18n: loaded " .. path .. " -- " .. n .. " strings")
            return t
        end
    end
    translations = try(lang) or (function()
        local prefix = lang:match("^([a-zA-Z]+)")
        if prefix and prefix ~= lang then return try(prefix) end
    end)()

    if translations then
        logger.dbg("bookshelf i18n: installed for language: " .. lang)
    end
end

--- Translation function: checks Bookshelf .po first, then KOReader gettext.
local function gettext(msgid)
    if translations then
        local t = translations[msgid]
        if t then return t end
    end
    return ko_gettext(msgid)
end

--- pgettext(context, msgid): for a msgid whose translation depends on where
--- it shows (xgettext keyword C_:1c,2). An untranslated entry shows the
--- English, never the plain msgid's translation, which is what it differs from.
local function pgettext(msgctxt, msgid)
    if translations then
        local t = translations[msgctxt .. CTX_SEP .. msgid]
        if t then return t end
    end
    local pg = type(ko_gettext) == "table" and rawget(ko_gettext, "pgettext")
    if pg then return pg(msgctxt, msgid) end
    return msgid
end

-- ngettext(singular, plural, n): the form for n, by the language's
-- Plural-Forms. A form missing from the .po (or no .po) gives the English
-- one. Use it through lib/bookshelf_plural (N_), which tests can stub out.
local _plural_fn
local function ngettext(s, p, n)
    n = tonumber(n) or 0
    if translations then
        if _plural_fn == nil then
            _plural_fn = require("lib/bookshelf_plural").compile(translations[PLURAL_KEY]) or false
        end
        local idx = _plural_fn and _plural_fn(n) or ((n == 1) and 0 or 1)
        local t = translations[s .. PLURAL_SEP .. idx]
        if t then return t end
    end
    return (n == 1) and s or p
end

return {
    _parsePO = parsePO,
    gettext  = gettext,
    pgettext = pgettext,
    ngettext = ngettext,
    getLang  = detectLang,
}
