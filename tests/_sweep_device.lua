-- tests/_sweep_device.lua
-- Shared by the page wipe suites (tests/_test_page_wipe.lua and
-- tests/_test_page_wipe_hardware.lua): set up the stub Device a suite handed
-- lib/bookshelf_page_wipe as a device that can, or cannot, sweep.
--
--   local D = dofile("tests/_sweep_device.lua")(Device, stored, PageWipe)
--
-- Device and stored are the suite's own tables (the module holds on to what
-- it required, so they are changed in place), PageWipe the module itself.
return function(Device, stored, PageWipe)
    local D = {}

    -- A device that can sweep: the capability, and a screen with both calls.
    -- `light`: the device announces a light sweep (a start-up patch's), which is used.
    function D.can_sweep(screen_extra, light)
        Device.canDoSwipeAnimation = function() return true end
        Device.screen = { setSwipeAnimations = function() end, setSwipeDirection = function() end,
                          getHWNightmode = function() return false end, night_mode = false,
                          swipe_changed_only = light and true or nil }
        for k, v in pairs(screen_extra or {}) do Device.screen[k] = v end
    end
    function D.can_sweep_light(screen_extra) D.can_sweep(screen_extra, true) end

    -- Back to an e-ink device with no sweep and nothing stored.
    function D.reset()
        Device.canDoSwipeAnimation = nil
        Device.screen = nil
        Device.hasEinkScreen = function() return true end
        package.loaded["ffi/framebuffer"] = nil
        for k in pairs(stored) do stored[k] = nil end
    end

    -- The strips a sweep is cut into, or nil for anything that is not one.
    function D.strips_of(v) return PageWipe.isSweep(v) and v.strips or nil end

    return D
end
