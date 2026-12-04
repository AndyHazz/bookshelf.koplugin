-- lib/bookshelf_plural.lua
--
-- Plural forms for Bookshelf's own translations.
--
-- N_(singular, plural, n) -> the string for n in the reader's language, the
-- way gettext's ngettext picks it: a language's .po says how many forms it
-- has and which one a number takes ("Plural-Forms: nplurals=3; plural=...").
-- Russian, Ukrainian and Slovak have a form for 2 to 4 that English has no
-- word for, so "n == 1 and one or other" read wrong there.
--
-- In code:   local N_ = require("lib/bookshelf_plural").ngettext
--            T(N_("%1 book", "%1 books", n), n)
-- The POT is made with --keyword=N_:1,2 so both strings reach it.
--
-- compile(expr) turns a Plural-Forms expression into a function of n. It
-- parses the C expression gettext uses (?:, ||, &&, comparisons, + - * / %,
-- !, parentheses, n and numbers) and never runs the text as code: a .po is
-- a file anyone can send in.

local M = {}

-- ── The expression ───────────────────────────────────────────────────────

local function tokenize(s)
    local toks, i = {}, 1
    while i <= #s do
        local c = s:sub(i, i)
        if c:match("%s") then
            i = i + 1
        elseif c:match("%d") then
            local num = s:match("^%d+", i)
            toks[#toks + 1] = { k = "num", v = tonumber(num) }
            i = i + #num
        elseif c == "n" then
            toks[#toks + 1] = { k = "n" }
            i = i + 1
        else
            local two = s:sub(i, i + 1)
            if two == "&&" or two == "||" or two == "==" or two == "!=" or two == "<=" or two == ">=" then
                toks[#toks + 1] = { k = two }
                i = i + 2
            elseif c:match("[%?:%(%)<>%+%-%*/%%!]") then
                toks[#toks + 1] = { k = c }
                i = i + 1
            else
                return nil
            end
        end
    end
    return toks
end

local function truthy(v) return v ~= 0 end
local function bool(b) return b and 1 or 0 end

-- Precedence climbing over the token list. Each parse function returns a
-- closure f(n) -> number.
local function parser(toks)
    local pos = 1
    local function peek() return toks[pos] and toks[pos].k end
    local function take(k)
        if peek() == k then pos = pos + 1 return true end
        return false
    end
    local ternary

    local function primary()
        local t = toks[pos]
        if not t then error("end of expression") end
        if t.k == "num" then pos = pos + 1; local v = t.v; return function() return v end end
        if t.k == "n" then pos = pos + 1; return function(n) return n end end
        if take("(") then
            local e = ternary()
            if not take(")") then error("missing )") end
            return e
        end
        if take("!") then
            local e = primary()
            return function(n) return bool(not truthy(e(n))) end
        end
        if take("-") then
            local e = primary()
            return function(n) return -e(n) end
        end
        error("unexpected " .. t.k)
    end

    local LEVELS = {
        { ["*"] = function(a, b) return a * b end,
          ["/"] = function(a, b) return b ~= 0 and math.floor(a / b) or 0 end,
          ["%"] = function(a, b) return b ~= 0 and math.fmod(a, b) or 0 end },
        { ["+"] = function(a, b) return a + b end, ["-"] = function(a, b) return a - b end },
        { ["<"] = function(a, b) return bool(a < b) end, ["<="] = function(a, b) return bool(a <= b) end,
          [">"] = function(a, b) return bool(a > b) end, [">="] = function(a, b) return bool(a >= b) end },
        { ["=="] = function(a, b) return bool(a == b) end, ["!="] = function(a, b) return bool(a ~= b) end },
    }
    local function binary(level)
        if level == 0 then return primary() end
        local left = binary(level - 1)
        while true do
            local op = LEVELS[level][peek() or ""]
            if not op then return left end
            pos = pos + 1
            local l, r = left, binary(level - 1)
            left = function(n) return op(l(n), r(n)) end
        end
    end
    local function logicalAnd()
        local left = binary(#LEVELS)
        while take("&&") do
            local l, r = left, binary(#LEVELS)
            left = function(n) return bool(truthy(l(n)) and truthy(r(n))) end
        end
        return left
    end
    local function logicalOr()
        local left = logicalAnd()
        while take("||") do
            local l, r = left, logicalAnd()
            left = function(n) return bool(truthy(l(n)) or truthy(r(n))) end
        end
        return left
    end
    ternary = function()
        local cond = logicalOr()
        if take("?") then
            local a = ternary()
            if not take(":") then error("missing :") end
            local b = ternary()
            return function(n) if truthy(cond(n)) then return a(n) end return b(n) end
        end
        return cond
    end
    return function()
        local e = ternary()
        if pos <= #toks then error("trailing " .. toks[pos].k) end
        return e
    end
end

-- compile(expr) -> function(n) -> form index (0-based), or nil when the
-- expression can't be read.
function M.compile(expr)
    if type(expr) ~= "string" then return nil end
    local toks = tokenize(expr)
    if not toks or #toks == 0 then return nil end
    local ok, e = pcall(parser(toks))
    if not ok then return nil end
    return function(n)
        local ok2, v = pcall(e, tonumber(n) or 0)
        return ok2 and math.floor(tonumber(v) or 0) or 0
    end
end

-- header(text) -> nplurals, expr from a .po header's Plural-Forms line.
function M.header(text)
    if type(text) ~= "string" then return nil end
    local line = text:match("Plural%-Forms:%s*([^\n]*)")
    if not line then return nil end
    local np = tonumber(line:match("nplurals%s*=%s*(%d+)"))
    local expr = line:match("plural%s*=%s*(.-);?%s*$")
    if expr then expr = expr:gsub(";%s*$", "") end
    return np, expr
end

-- ── The lookup ───────────────────────────────────────────────────────────

-- ngettext(singular, plural, n): through Bookshelf's translations when they
-- can answer, else English. A test that stands a gettext-only i18n in gets
-- English too.
function M.ngettext(singular, plural, n)
    local ok, I = pcall(require, "lib/bookshelf_i18n")
    if ok and type(I) == "table" and type(I.ngettext) == "function" then
        local ok2, s = pcall(I.ngettext, singular, plural, n)
        if ok2 and type(s) == "string" then return s end
    end
    return (tonumber(n) == 1) and singular or plural
end

return M
