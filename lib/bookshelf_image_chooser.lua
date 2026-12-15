--[[
Image file picker: KOReader's PathChooser, except a tap on a file picks it.

PathChooser ignores taps on files (a long press opens "Choose this file?"),
which suits a picker that might pick a folder too. Bookshelf's image
pickers only ever pick a file, and the list is already filtered to images,
so a tap that does nothing reads as broken. Folders still open on a tap,
and a long press still asks first, with the file's size and date.

    ImageChooser.show{ title = ..., path = ..., onConfirm = function(path) end }

file_filter defaults to image files; select_file/show_files are set here.
]]

local ImageChooser = {}

local Chooser -- built on first use, so requiring this module stays cheap

local function chooserClass()
    if Chooser then return Chooser end
    local PathChooser = require("ui/widget/pathchooser")
    local UIManager = require("ui/uimanager")
    local ffiUtil = require("ffi/util")
    local lfs = require("libs/libkoreader-lfs")
    Chooser = PathChooser:extend{}
    function Chooser:onMenuSelect(item)
        local path = item and item.path
        -- "/." is the current-folder row; ".." and folders navigate.
        if type(path) == "string" and path:sub(-2) ~= "/." then
            local real = ffiUtil.realpath(path)
            local attr = real and lfs.attributes(real)
            if attr and attr.mode == "file" then
                local onConfirm = self.onConfirm
                UIManager:close(self)
                if onConfirm then onConfirm(real) end
                return true
            end
        end
        return PathChooser.onMenuSelect(self, item)
    end
    return Chooser
end

function ImageChooser.new(opts)
    local o = {}
    for k, v in pairs(opts or {}) do o[k] = v end
    o.select_directory = false
    o.select_file      = true
    o.show_files       = true
    if not o.file_filter then
        local ImageSource = require("lib/bookshelf_image_source")
        o.file_filter = function(file) return ImageSource.isImageFile(file) end
    end
    return chooserClass():new(o)
end

function ImageChooser.show(opts)
    local chooser = ImageChooser.new(opts)
    require("ui/uimanager"):show(chooser)
    return chooser
end

return ImageChooser
