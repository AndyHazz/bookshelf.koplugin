-- lib/bookshelf_shelf_poses.lua
--
-- A hand-ordered shelf's hand-set looks: books the reader faced out, turned
-- spine out or laid flat from Arrange, kept on the shelf as
-- tab.spine_poses = { [filepath] = "out" | "spine" | "flat" }. On its own so
-- the Arrange code can read it without the spine planner.

local M = {}

-- posesOf(tab) -> { [filepath] = "out" | "spine" | "flat" } or nil: the books
-- on this shelf the reader set by hand from Arrange (tab.spine_poses), over
-- whatever the shelf's Face out reasons say. Lay flat and Face out are on
-- offer on every hand-ordered Spines shelf. Before, they were a "Choose for
-- each book" shelf's alone and kept inside that choice (spine_face_out.spine
-- and .flat): those are read too, under the map, so a shelf set up then is
-- unchanged.
function M.posesOf(tab)
    if type(tab) ~= "table" then return nil end
    local out, any = {}, false
    local v = tab.spine_face_out
    if type(v) == "table" and v.chosen then
        for _i, k in ipairs({ "spine", "flat" }) do
            if type(v[k]) == "table" then
                for fp, on in pairs(v[k]) do
                    if on then out[fp] = k; any = true end
                end
            end
        end
    end
    if type(tab.spine_poses) == "table" then
        for fp, p in pairs(tab.spine_poses) do
            if p == "out" or p == "spine" or p == "flat" then out[fp] = p; any = true end
        end
    end
    return any and out or nil
end

return M
