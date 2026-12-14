-- Image picker: a tap on a file picks it; folders still navigate.
package.path = "./?.lua;" .. package.path

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1; print("PASS " .. name)
    else fail = fail + 1; print("FAIL " .. name .. ": " .. tostring(err)) end
end

local closed, shown, base_selects = {}, {}, {}
local FILES = { ["/books/a.jpg"] = "file", ["/books/sub"] = "directory" }

local PathChooser = {}
PathChooser.__index = PathChooser
function PathChooser:extend(o) o = o or {}; o.__index = o; return setmetatable(o, self) end
function PathChooser:new(o) o = o or {}; return setmetatable(o, self) end
function PathChooser:onMenuSelect(item) base_selects[#base_selects + 1] = item.path; return true end

package.loaded["ui/widget/pathchooser"] = PathChooser
package.loaded["ui/uimanager"] = {
    close = function(_, w) closed[#closed + 1] = w end,
    show  = function(_, w) shown[#shown + 1] = w end,
}
package.loaded["ffi/util"] = { realpath = function(p) return p end }
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(p) local m = FILES[p]; return m and { mode = m } or nil end,
}
package.loaded["lib/bookshelf_image_source"] = {
    isImageFile = function(f) return f:match("%.jpg$") ~= nil end,
}

local ImageChooser = require("lib/bookshelf_image_chooser")

test("a tap on a file picks it and closes the picker", function()
    local got
    local c = ImageChooser.show{ path = "/books", onConfirm = function(p) got = p end }
    assert(shown[#shown] == c, "not shown")
    assert(c:onMenuSelect({ path = "/books/a.jpg" }) == true)
    assert(got == "/books/a.jpg", "onConfirm got " .. tostring(got))
    assert(closed[#closed] == c, "picker not closed")
end)

test("a tap on a folder still opens it", function()
    local got
    local c = ImageChooser.new{ onConfirm = function(p) got = p end }
    local n = #base_selects
    c:onMenuSelect({ path = "/books/sub" })
    assert(got == nil, "a folder was picked")
    assert(base_selects[n + 1] == "/books/sub", "did not navigate")
end)

test("the current-folder row is left to PathChooser", function()
    local c = ImageChooser.new{ onConfirm = function() error("picked") end }
    local n = #base_selects
    c:onMenuSelect({ path = "/books/." })
    assert(base_selects[n + 1] == "/books/.")
end)

test("file-only picking with an image filter by default", function()
    local c = ImageChooser.new{ title = "T" }
    assert(c.select_file == true and c.select_directory == false and c.show_files == true)
    assert(c.file_filter("x.jpg") and not c.file_filter("x.epub"))
    assert(c.title == "T")
end)

test("every image picker uses it", function()
    local W = io.open("lib/bookshelf_widget.lua"):read("*a")
    local P = io.open("lib/bookshelf_widget_book_popup.lua"):read("*a")
    for _, fn in ipairs{ "_pickFolderImage", "_pickStackImage" } do
        local body = W:match("function BookshelfWidget:" .. fn .. "%(.-\nend\n")
        assert(body, fn .. " not found")
        assert(body:find("bookshelf_image_chooser", 1, true), fn .. " not using it")
        assert(not body:find("ui/widget/pathchooser", 1, true), fn .. " still uses PathChooser")
    end
    local body = P:match("function BookshelfWidget:_pickBookCoverFromDevice%(.-\nend\n")
    assert(body and body:find("bookshelf_image_chooser", 1, true), "cover picker not using it")
    local E = io.open("lib/bookshelf_chip_editor.lua"):read("*a")
    local tile = E:match("local function chooseImage%(on_done%).-\n            end\n")
    assert(tile and tile:find("bookshelf_image_chooser", 1, true), "tile image picker not using it")
    assert(not tile:find("ui/widget/pathchooser", 1, true), "tile image picker still uses PathChooser")
end)

print(string.format("%d pass, %d fail", pass, fail))
if fail > 0 then os.exit(1) end
