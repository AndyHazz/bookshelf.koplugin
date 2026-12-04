-- tests/_test_color_picker_lazy_stubs.lua
-- The colour picker module is attached lazily (main.lua): a stub on the
-- plugin requires it on first use. Every method attach() adds needs its
-- stub, or the first picker of a session that is not the single colour's
-- (the pair picker: Panel colors, a module card's or a box's colors) is a
-- nil method.
package.path = "./?.lua;" .. package.path
local t = dofile("tests/_helpers.lua").runner()

local function read(p) local f = assert(io.open(p)); local s = f:read("*a"); f:close(); return s end

t.test("every method attach() adds has a lazy stub that reaches it", function()
    local palette, main = read("lib/bookshelf_color_palette.lua"), read("main.lua")
    local attach = assert(palette:match("function M%.attach%(Bookshelf%)(.-)\nend\n"), "attach moved")
    local n = 0
    for name in attach:gmatch("function Bookshelf:([%w_]+)%(") do
        n = n + 1
        local stub = main:match("\nfunction Bookshelf:" .. name .. "%(%.%.%.%)\n(.-)\nend\n")
        assert(stub, "no lazy stub for " .. name)
        -- Run the stub against a fake palette: it attaches, then calls the real one.
        local Bookshelf, got = {}, nil
        local fake = { attach = function(B) B[name] = function(self, a) got = { self, a } end end }
        local env = setmetatable({ Bookshelf = Bookshelf,
            require = function(m) assert(m == "lib/bookshelf_color_palette", m); return fake end }, { __index = _G })
        local code = "function Bookshelf:" .. name .. "(...)\n" .. stub .. "\nend"
        local fn
        if setfenv then fn = assert(loadstring(code)); setfenv(fn, env)
        else fn = assert(load(code, name, "t", env)) end
        fn()
        local inst = setmetatable({}, { __index = Bookshelf })
        inst[name](inst, "spec")
        assert(got and got[1] == inst and got[2] == "spec", name .. " stub did not reach the real method")
    end
    assert(n >= 2, "attach defines fewer methods than expected")
end)

t.done()
