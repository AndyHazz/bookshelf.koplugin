-- tests/_test_subshelf_tile_image.lua
-- Issue 564: a shelf inside a shelf of shelves can show a picture of its own
-- on its tile, as a folder can. Chosen in the shelf's editor and kept on the
-- shelf (tab.tile_image); _subShelfItems hands it to the tile record as
-- custom_image, only while the file is there; FolderStack draws it in place
-- of the covers, as it draws a folder's image.
--
-- Usage (from plugin root): lua tests/_test_subshelf_tile_image.lua

package.path = "./?.lua;./?/init.lua;" .. package.path
local helpers = dofile("tests/_helpers.lua")
local t  = helpers.runner()
local eq = helpers.eq

local src = io.open("lib/bookshelf_widget.lua"):read("a")
local body = src:match("(function BookshelfWidget:_subShelfItems%(tab, offset, limit%).-\nend\n)")
assert(body, "_subShelfItems is missing")

local children, files = {}, {}
local TabModel = { childrenOf = function() return children end }
local env = setmetatable({
    Repo = { buildBookMeta = function(fp) return { filepath = fp } end },
    BookshelfSettings = { read = function() return nil end },
    _ = function(s) return s end,
    require = function(name)
        if name == "lib/bookshelf_tab_model" then return TabModel end
        if name == "lib/bookshelf_scaled_cover_cache" then return { has = function() return false end } end
        if name == "libs/libkoreader-lfs" then
            return { attributes = function(p, what) return files[p] and "file" or nil end }
        end
        return require(name)
    end,
}, { __index = _G })
local BookshelfWidget = {}
local chunk = assert(load("local BookshelfWidget = ...\n" .. body, "=subshelf_items", "t", env))
chunk(BookshelfWidget)
local W = setmetatable({ _subShelfCoverFps = function() return { "/b.epub" } end,
    _subShelfMemberFps = function() return {} end }, { __index = BookshelfWidget })

t.test("a shelf's own picture goes on its tile", function()
    children = { { id = "a", label = "Drama", tile_image = "/img/drama.png" },
                 { id = "b", label = "Favs" } }
    files = { ["/img/drama.png"] = true }
    local out = W:_subShelfItems({ id = "sos", hide_add_tile = true }, 0, 10)
    eq(out[1].custom_image, "/img/drama.png")
    eq(out[2].custom_image, nil)
end)

t.test("a picture that has gone leaves the covers", function()
    children = { { id = "a", label = "Drama", tile_image = "/img/gone.png" } }
    files = {}
    local out = W:_subShelfItems({ id = "sos", hide_add_tile = true }, 0, 10)
    eq(out[1].custom_image, nil)
end)

t.test("FolderStack draws the record's picture, a folder's image otherwise", function()
    local fs = io.open("lib/bookshelf_folder_stack.lua"):read("a")
    assert(fs:find("custom_image_path = self.folder.custom_image\n", 1, true),
        "the tile's picture is not read off the record")
    assert(fs:find("or (self.folder.path and ImageSource.resolveFolderImage(self.folder.path))", 1, true),
        "a folder's own image is no longer looked up")
end)

t.test("the shelf editor offers it, for a shelf inside a shelf of shelves only", function()
    local ed = io.open("lib/bookshelf_chip_editor.lua"):read("a")
    local at = ed:find('T(_("Tile image: %1")', 1, true)
    assert(at, "no Tile image card")
    local guard = ed:sub(1, at):match(".*\n(%s*if draft.parent ~= nil and not draft.card_only then)")
    assert(guard, "the card is not limited to a shelf inside a shelf of shelves")
end)

t.done()
