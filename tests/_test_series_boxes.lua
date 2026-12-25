package.path = "./?.lua;" .. package.path
local runner = dofile("tests/_helpers.lua").runner()
local H = { test = runner.test, finish = runner.done }
function H.eq(a, b, message)
    assert(a == b, (message or "Mismatch") .. ": expected " .. tostring(b) .. ", got " .. tostring(a))
end
function H.widget()
    local W = {}
    function W:extend(o) self.__index = self; return setmetatable(o or {}, self) end
    function W:new(o)
        o = self:extend(o)
        if o.init then o:init() end
        return o
    end
    return W
end
local Boxes = require("lib/bookshelf_series_boxes")
local settings={}
package.loaded["lib/bookshelf_settings_store"] = {
    read=function(k) return settings[k] end, isTrue=function(k) return settings[k]==true end,
    generation=function() return 0 end,
}
package.loaded["lib/bookshelf_i18n"] = {gettext=function(s) return s end}

local function source(file)
    local f = assert(io.open("lib/" .. file .. ".lua"))
    local text = f:read("*a"); f:close(); return text
end
local function compile(code, env)
    setmetatable(env, {__index=_G})
    if setfenv then local f=assert(loadstring(code)); setfenv(f, env); return f end
    return assert(load(code, "series boxes", "t", env))
end
local shelf_source = source("bookshelf_spine_shelf")
local flat_body = assert(shelf_source:match("function SpineShelf%._flattenItems%(items, stacked%)\n(.-)\nend"))
local native_flatten = compile("return function(items)\n" .. flat_body .. "\nend", {})()
local function book(n, series, dir)
    return {filepath=(dir or "/books") .. "/" .. tostring(n) .. ".epub", filename=tostring(n)..".epub",
        title="Book "..n, series_name=series, series_num=tostring(n), author="Vilhelm Moberg",
        has_cover=true, shelf_section_path=dir}
end
local function members(n, name, dir)
    local out={}; for i=1,n do out[i]=book(i,name,dir) end; return out
end

H.test("loose metadata series become one box in place without changing source records", function()
    local a, b = book(4,"Utvandrarna"), book(1,"Utvandrarna")
    a.cover_bb = "borrowed"
    local single = book(0)
    local raw={single,a,b}
    local out=Boxes.prepare(raw)
    H.eq(#out,2); H.eq(out[1],single)
    local box=out[2]
    assert(Boxes.isBox(box)); H.eq(#box.books,2); H.eq(box.first_book.filepath,b.filepath)
    H.eq(box.books[2].filepath,a.filepath); H.eq(box.books[2].cover_bb,nil)
    H.eq(box.filepath,nil); H.eq(box.series_num,nil); H.eq(box.title,"Utvandrarna")
    H.eq(#raw,3); H.eq(raw[2],a); H.eq(a.cover_bb,"borrowed"); H.eq(a._series_box,nil)
end)

H.test("grouped series preserve all volumes, remove duplicates and use numeric order", function()
    local raw={series_name="Saga", books={book(10,"Saga"),book(2,"Saga"),book(2,"Saga"),book(1,"Saga")}}
    local box=Boxes.prepare({raw})[1]
    H.eq(#box.books,3); H.eq(box.first_book.series_num,"1")
    H.eq(box.books[2].series_num,"2"); H.eq(box.books[3].series_num,"10")
    H.eq(#raw.books,4); H.eq(raw.books[1].series_num,"10")
    H.eq(Boxes.prepare({box})[1],box)
end)

H.test("metadata-free folders, distinct sections and standalone books are not merged", function()
    local a,b=book(1),book(2)
    a.shelf_section,b.shelf_section="Fiction","Fiction"
    local one,two=book(1,"Saga","/one"),book(2,"Saga","/two")
    local out=Boxes.prepare({a,b,one,two})
    H.eq(#out,4); H.eq(out[1],a); H.eq(out[2],b)
    -- one volume per section: each stays a plain book, not a box of one
    H.eq(out[3],one); H.eq(out[4],two)
end)

H.test("a series with one volume on the shelf stays a book", function()
    local lone=book(3,"Saga")
    local out=Boxes.prepare({book(0),lone})
    H.eq(#out,2); H.eq(out[2],lone); assert(not Boxes.isBox(out[2]))
    local dup={series_name="Saga",books={lone,lone}}
    H.eq(Boxes.prepare({dup})[1],lone)
    local pair=Boxes.prepare({{series_name="Saga",books={book(1,"Saga"),book(2,"Saga")}}})[1]
    assert(Boxes.isBox(pair))
end)

H.test("author shelves retain raw membership and compact only their display list", function()
    local raw={kind="author",series_name="Moberg",books={book(0),book(1,"Saga"),book(2,"Saga")}}
    local group=Boxes.prepare({raw})[1]
    H.eq(group.books,raw.books); H.eq(#group.books,3)
    H.eq(#group._series_display_books,2)
    local flat=native_flatten({group})
    H.eq(#flat,2); H.eq(flat[1].book,raw.books[1]); H.eq(flat[2].item,group)
    assert(Boxes.isBox(flat[2].book)); H.eq(flat[2].section_label,nil)
    H.eq(Boxes.displayCount(group),2)
    H.eq(#native_flatten({raw}),3) -- standalone component remains native
end)

H.test("boxes flatten to a single drillable item with unchanged item indices", function()
    local items=Boxes.prepare({{series_name="Saga",books=members(80,"Saga")},book(0)})
    local flat=native_flatten(items)
    H.eq(#flat,2); H.eq(flat[1].book,items[1]); H.eq(flat[1].item_idx,1)
    H.eq(flat[2].item_idx,2); H.eq(flat[1].section_label,nil)
    H.eq(#flat[1].book.books,80); H.eq(Boxes.displayCount(items[1]),1)
end)

-- ── A paged source's books (issue 640) ──────────────────────────────────────
-- A fetch-mode source (a library server's, MangaDex) stamps every record with its
-- kind. Its books are boxed on the shelf itself (box_paged) and left in the
-- source's order inside one of its folders, where every record carries the
-- folder's series. Records come through Sources.fetch, as on a shelf.
local Sources=require("lib/bookshelf_sources")
local demo_records={}
assert(Sources.register("demo640",{api=1,label=function() return "Demo" end,
    available=function() return true end,remote_prefix="demo640://",
    fetch=function() return demo_records,#demo_records end}))
local function fetched(records)
    demo_records=records
    return assert(Sources.fetch("demo640",{kind="demo640"},nil,0,100))
end
local function dbook(n, series, remote)
    local fp=remote and ("demo640://book/"..n) or ("/demo/"..n..".cbz")
    return {filepath=fp,title="Book "..n,series_name=series,series_index=n}
end
local function dfolder(id, title)
    return {is_folder=true,series=true,id=id,title=title}
end

H.test("a paged source's books are boxed at the top level", function()
    local recs=fetched({dbook(1,"Harry Potter"),dbook(9),dbook(2,"Harry Potter"),dbook(3,"Harry Potter")})
    H.eq(recs[1].source_kind,"demo640")
    local out=Boxes.prepare(recs,nil,{box_paged=true})
    H.eq(#out,2); assert(Boxes.isBox(out[1]),"the series was not boxed")
    H.eq(#out[1].books,3); H.eq(out[1].series_name,"Harry Potter"); H.eq(out[2],recs[2])
end)

H.test("without box_paged a paged source's books keep the source's order", function()
    -- A title's level, as MangaDex gives it: every record, on the device or
    -- not, carries the title's series. Boxed, the level was one box of itself.
    local recs=fetched({dbook(1,"T"),dbook(2,"T",true),dbook(3,"T",true),dbook(4,"T")})
    local out=Boxes.prepare(recs)
    H.eq(#out,4)
    for i=1,4 do H.eq(out[i],recs[i]) end
end)

H.test("box_paged reaches the books of a folder that is not a series", function()
    -- A source's Authors level: a folder carrying its books (issue 588).
    local recs=fetched({{is_folder=true,id="jkr",title="J.K. Rowling",
        books={dbook(1,"Harry Potter"),dbook(2,"Harry Potter"),dbook(9)}}})
    H.eq(#Boxes.prepare(recs,nil,{box_paged=true})[1]._series_display_books,2)
    H.eq(#Boxes.prepare(recs)[1]._series_display_books,3)
end)

H.test("same-named series folders without books stay two folders", function()
    -- Two titles both called "Oneshot", not probed yet. Boxed together, the
    -- box opened the first one only and the second could not be reached.
    local recs=fetched({dfolder("a","Oneshot"),dfolder("b","Oneshot")})
    H.eq(recs[1].series_name,"Oneshot"); assert(recs[1].source_nav)
    local out=Boxes.prepare(recs,nil,{box_paged=true})
    H.eq(#out,2); H.eq(out[1],recs[1]); H.eq(out[2],recs[2])
end)

H.test("a series folder stays out of the box of its series' loose books", function()
    local recs=fetched({dfolder("s","Saga"),dbook(1,"Saga"),dbook(2,"Saga")})
    local out=Boxes.prepare(recs,nil,{box_paged=true})
    H.eq(#out,2); H.eq(out[1],recs[1])
    assert(Boxes.isBox(out[2]),"the loose books were not boxed"); H.eq(#out[2].books,2)
    for _,m in ipairs(out[2].books) do assert(not m.source_nav,"the folder went into the box") end
end)
Sources.unregister("demo640")

-- ── The slipcase: geometry, widget, row ───────────────────────────────────
-- Stubs for what the box reaches for. The spine layout is the real one (pure
-- maths); the spine shelf answers only the four things a box asks of it, and
-- its spine slot records where it is painted.
package.loaded["device"]={screen={scaleBySize=function(_,n) return n end}}
package.loaded["lib/bookshelf_space"]={px=function(n) return n end,padding={default=4,small=2}}
package.loaded["ffi/blitbuffer"]={ColorRGB32=function(r,g,b,a) return {r=r,g=g,b=b,a=a} end,
    new=function(w,h) local t={w=w,h=h}
        function t:paintRectRGB32() end
        function t:paintRect() end
        function t:blitFrom() end
        function t:getType() return 1 end
        function t:free() end
        return t end}
local W=H.widget()
function W:getSize() return self.dimen or {w=self.width or 0,h=self.height or 0} end
function W:paintTo(bb,x,y) bb:paintRect(x,y,self.width,self.height,"cover") end
function W:free() end
for _,name in ipairs({"ui/widget/container/inputcontainer","ui/geometry","ui/gesturerange",
        "ui/widget/horizontalgroup","ui/widget/horizontalspan","ui/widget/overlapgroup"}) do
    package.loaded[name]=W
end
-- Text a face size wide per character, so a name's width follows its size.
local Text=W:extend{}
function Text:init()
    local size=self.face.size or 12
    -- Characters, not bytes: a hairline space is three bytes.
    local w=#(self.text:gsub("[\128-\191]",""))*size
    if self.max_width and w>self.max_width then w=self.max_width; self.cut=true end
    self.dimen={w=math.max(1,w),h=size}
end
function Text:paintTo(bb,x,y) bb:paintRect(x,y,self.dimen.w,self.dimen.h,"text:"..self.text) end
package.loaded["lib/bookshelf_colour_text"]=Text
package.loaded["lib/bookshelf_fonts"]={getFace=function(_,_,size) return {size=size} end,
    getUIFontFace=function() return "cfont" end, bundledFaceId=function() return "Inter-ExtraBold.ttf" end}
package.loaded["lib/bookshelf_night_mode_sync"]={active=function() return false end}
local finished={}
package.loaded["lib/bookshelf_book_repository"]={
    readProgress=function(fp) return nil, finished[fp] and "finished" or nil end,
    buildBookMeta=function() return {} end,
}
package.loaded["lib/bookshelf_spine_widget"]=W
local painted_slots
local Slot=W:extend{}
function Slot:_renderIntoAt(bb,x,y)
    painted_slots[#painted_slots+1]={x=x,y=y,w=self.width,h=self.height,
        body=self.entry.body,marks=self.entry.marks,no_top_edge=self.entry.no_top_edge,
        label=self.entry.label}
    bb:paintRect(x,y,self.width,self.height,"spine")
end
package.loaded["lib/bookshelf_spine_shelf"]={
    titleSize=function(ref) return math.max(8,math.min(18,math.floor((ref or 22)*.5))) end,
    textHeight=function(size) return math.floor(size*1.5) end,
    cachedProgress=function() return nil end,
    bookLook=function() return {r=90,g=120,b=80,aspect=1.5} end,
    shownLook=function() return {r=90,g=120,b=80,aspect=1.5} end, shownTitle=function(t) return t end, seriesNamedAround=function() return false end,
    boardColor=function() return "board" end,
    _SpineBookSlot=Slot,
}
-- No series images unless a test sets one.
package.loaded["lib/bookshelf_image_source"]={resolveStackImage=function() return nil end}
local BoxWidget=require("lib/bookshelf_series_box_widget")

-- A drawing surface that fails on any paint outside the box's rectangle.
local function surface(x0,y0,w,h)
    local bb={rects={}}
    function bb:paintRect(x,y,rw,rh,what)
        assert(x>=x0 and y>=y0 and x+rw<=x0+w and y+rh<=y0+h,
            string.format("%s painted outside the box: %d,%d %dx%d",tostring(what),x,y,rw,rh))
        self.rects[#self.rects+1]={x=x,y=y,w=rw,h=rh,what=what}
    end
    bb.paintRectRGB32=bb.paintRect
    function bb:addblitFrom(_,x,y,_,_,rw,rh) self:paintRect(x,y,rw,rh,"art") end
    function bb:getType() return 1 end
    return bb
end
local BASE={w=160,face_h=240,depth=8,h=248,ref_w_dp=22}

H.test("tap and double-tap open the series, hold uses its menu, never opens a book", function()
    local box=Boxes.box(members(4,"Saga"),"Saga")
    local shape=Boxes.geometry(box,BASE,{content_w=800})
    local taps,holds=0,0
    local w=BoxWidget:new{entry={book=box,series_box=shape},width=shape.w,height=300,
        callbacks={on_series_tap=function(g) H.eq(g,box); taps=taps+1 end,
            on_series_hold=function(g) H.eq(g,box); holds=holds+1 end,
            on_book_tap=function() error("Must not open a member book") end}}
    H.eq(w:onTap(),true); H.eq(w:onDoubleTap(),true); H.eq(w:onHold(),true)
    H.eq(taps,2); H.eq(holds,1)
end)

H.test("every box carries its read count, whether or not all its books show", function()
    local few=Boxes.box(members(3,"Saga"),"Saga")
    local w=BoxWidget:new{entry={book=few,series_box=Boxes.geometry(few,BASE,{content_w=2000})},width=200,height=300}
    H.eq(w.count.text,"0\xE2\x80\x8A/\xE2\x80\x8A3")
    local many=Boxes.box(members(12,"Saga"),"Saga")
    finished[many.books[1].filepath]=true; finished[many.books[2].filepath]=true
    w=BoxWidget:new{entry={book=many,series_box=Boxes.geometry(many,BASE,{content_w=2000})},width=400,height=300}
    H.eq(w.count.text,"2\xE2\x80\x8A/\xE2\x80\x8A12")
end)

-- ── The spine-out box (Series boxes: Spines) ────────────────────────────────
-- A box at the front of the plank like a spine, its books spine-out with the
-- first cover printed across them and its read count on the lid.
local SPINES={series_box_style="spines",content_w=2000}

H.test("a Spines box is no wider than two face-out covers, and keeps the true count", function()
    for _,n in ipairs({2,3,8,9,40}) do
        local box=Boxes.box(members(n,"Saga"),"Saga")
        local g=Boxes.geometry(box,BASE,SPINES)
        H.eq(g.style,"spines")
        assert(g.w<=2*BASE.w, "box wider than two face-out covers")
        assert(#g.spines>=1 and #g.spines<=n); H.eq(g.count,n)
        local sum=2*g.border
        for i,sp in ipairs(g.spines) do H.eq(sp.member,i); sum=sum+sp.w end
        H.eq(g.w,sum); H.eq(g.h,BASE.h); H.eq(g.face_h,BASE.face_h)
        H.eq(g.inner_h+g.strip_h+2*g.border,g.face_h)
    end
    local long=Boxes.geometry(Boxes.box(members(40,"Saga"),"Saga"),BASE,SPINES)
    assert(#long.spines<40, "forty spines fitted two covers' width")
    assert(long.w>BASE.w, "a long series' box stopped at one cover's width")
    assert(long.w+long.spines[1].w>2*BASE.w, "the box stopped short of two covers' width")
    H.eq(Boxes.geometry(book(1),BASE,SPINES),nil)
end)

H.test("a Spines box never runs past the row, dropping spines rather than squeezing them", function()
    local box=Boxes.box(members(8,"Saga"),"Saga")
    local wide=Boxes.geometry(box,BASE,SPINES)
    for _,cw in ipairs({60,120,200,400}) do
        local g=Boxes.geometry(box,BASE,{series_box_style="spines",content_w=cw})
        assert(g.w<=cw,"box wider than the row at "..cw)
        for i,sp in ipairs(g.spines) do H.eq(sp.w,wide.spines[i].w) end
    end
end)

H.test("a Spines box casts one shadow, its own footprint", function()
    local g=Boxes.geometry(Boxes.box(members(5,"Saga"),"Saga"),BASE,SPINES)
    local cols=Boxes.shadowColumns(g,100,5)
    H.eq(#cols,1); H.eq(cols[1].x,100); H.eq(cols[1].w,g.w); H.eq(cols[1].h,g.h)
end)

H.test("a Spines box paints its spines in two passes, the cover between them", function()
    for _,n in ipairs({2,5,12}) do
        local box=Boxes.box(members(n,"Saga"),"Saga")
        local shape=Boxes.geometry(box,BASE,{series_box_style="spines",content_w=900})
        local w=BoxWidget:new{entry={book=box,series_box=shape},width=shape.w,height=300}
        painted_slots={}
        local bb=surface(20,10,shape.w,300)
        w:paintTo(bb,20,10)
        H.eq(#painted_slots,2*#shape.spines)
        for i,sl in ipairs(painted_slots) do
            H.eq(sl.body,i<=#shape.spines, "bodies first, then the lettering")
            H.eq(sl.no_top_edge,true,"a boxed spine drew its own page top")
            assert(sl.label~="", "a boxed spine lost its title")
        end
        local art
        for _,r in ipairs(bb.rects) do if r.what=="art" then art=r end end
        assert(art, "no cover over the spines")
        H.eq(art.y,painted_slots[1].y)
        local name,count
        for _,r in ipairs(bb.rects) do
            if r.what=="text:Saga" then name=r end
        end
        assert(name, "the series name is missing")
        assert(w.count, "the read count is missing")
    end
end)

-- A first book with no cover yet (not extracted) or none at all would spread
-- its placeholder across the spines: its title and author as big faint
-- letters behind theirs. The spines stay plain until a real cover is there.
H.test("a Spines box prints no cover across its spines until the first book has a real one", function()
    for _,hc in ipairs({false,"nil"}) do
        local ms=members(3,"Saga")
        if hc=="nil" then ms[1].has_cover=nil else ms[1].has_cover=hc end
        local box=Boxes.box(ms,"Saga")
        local shape=Boxes.geometry(box,BASE,{series_box_style="spines",content_w=900})
        local w=BoxWidget:new{entry={book=box,series_box=shape},width=shape.w,height=300}
        painted_slots={}
        local bb=surface(20,10,shape.w,300)
        w:paintTo(bb,20,10)
        for _,r in ipairs(bb.rects) do
            assert(r.what~="art", "printed a placeholder across the spines (has_cover="..tostring(hc)..")")
        end
        H.eq(#painted_slots,2*#shape.spines, "the spines were not painted")
    end
end)

-- Each spine takes the colour of the strip of the first cover it stands
-- behind, so the band behind its title matches the picture.
H.test("a Spines box colours each spine from the strip of the cover behind it", function()
    local SS=package.loaded["lib/bookshelf_spine_shelf"]
    local asked={}
    SS.lookFromRegion=function(_bb,x,y,w,h) asked[#asked+1]={x=x,y=y,w=w,h=h}; return {r=x,g=1,b=2} end
    local box=Boxes.box(members(4,"Saga"),"Saga")
    local shape=Boxes.geometry(box,BASE,{series_box_style="spines",content_w=900})
    local w=BoxWidget:new{entry={book=box,series_box=shape},width=shape.w,height=300}
    painted_slots={}
    w:paintTo(surface(20,10,shape.w,300),20,10)
    H.eq(#asked,#shape.spines)
    local x=0
    for i,sl in ipairs(w.slots) do
        H.eq(asked[i].x,x); H.eq(asked[i].w,sl.width); H.eq(asked[i].h,shape.inner_h)
        H.eq(sl.entry.look.r,x,"a spine kept its own book's colour")
        H.eq(sl.entry.look.aspect,1.5,"the spine lost its book's shape")
        x=x+sl.width
    end
    -- No cover across the spines: they keep their own books' colours.
    asked={}
    local ms=members(3,"Saga"); ms[1].has_cover=false
    local bare=Boxes.box(ms,"Saga")
    local bs=Boxes.geometry(bare,BASE,{series_box_style="spines",content_w=900})
    local bw=BoxWidget:new{entry={book=bare,series_box=bs},width=bs.w,height=300}
    bw:paintTo(surface(20,10,bs.w,300),20,10)
    H.eq(#asked,0,"sampled a picture that is not there")
    H.eq(bw.slots[1].entry.look.r,90)
    SS.lookFromRegion=nil
end)

-- A series' own image (its long-press menu, or the image library's series/
-- folder) goes across the spines in place of the first cover, as it does on
-- the slipcase and on series stacks in covers view: even when the first
-- book has no cover of its own.
H.test("a Spines box prints the series' own image across its spines", function()
    local saved=package.loaded["lib/bookshelf_image_source"]
    local loaded={}
    package.loaded["lib/bookshelf_image_source"]={
        resolveStackImage=function(kind,name) return (kind=="series" and name=="Saga") and "/lib/series/Saga.jpg" or nil end,
        imageSizeTag=function() return "600x900" end,
        loadImage=function(path,w,h)
            loaded[#loaded+1]=path
            local img=package.loaded["ffi/blitbuffer"].new(w,h)
            function img:getWidth() return w end
            function img:getHeight() return h end
            function img:copy() return self end
            return img
        end,
    }
    local ms=members(4,"Saga"); ms[1].has_cover=false
    local box=Boxes.box(ms,"Saga")
    local shape=Boxes.geometry(box,BASE,{series_box_style="spines",content_w=900})
    local w=BoxWidget:new{entry={book=box,series_box=shape},width=shape.w,height=300}
    H.eq(w.custom_path,"/lib/series/Saga.jpg")
    painted_slots={}
    local bb=surface(20,10,shape.w,300)
    w:paintTo(bb,20,10)
    H.eq(loaded[1],"/lib/series/Saga.jpg","the series image was not loaded")
    local art
    for _,r in ipairs(bb.rects) do if r.what=="art" then art=r end end
    assert(art,"the series image did not go across the spines")
    package.loaded["lib/bookshelf_image_source"]=saved
end)

-- One seam between two books, as wide as the one between an end book and
-- the case: each spine drew its own edge, so two books met at a double seam.
H.test("a Spines box has one seam between books, the width of those at its ends", function()
    local box=Boxes.box(members(5,"Saga"),"Saga")
    local shape=Boxes.geometry(box,BASE,{series_box_style="spines",content_w=900})
    local w=BoxWidget:new{entry={book=box,series_box=shape},width=shape.w,height=300}
    painted_slots={}
    local bb=surface(20,10,shape.w,300)
    w:paintTo(bb,20,10)
    local iy=10+300-shape.h+shape.lid+shape.border
    local seams={}
    for _,r in ipairs(bb.rects) do
        if type(r.what)=="table" and r.what.r==0 and r.what.g==0 and r.what.b==0
                and r.y==iy and r.h==shape.inner_h then
            seams[#seams+1]=r.x
        end
    end
    H.eq(#seams,#shape.spines+1,"a seam per edge, not one per gap")
    table.sort(seams)
    for i=2,#seams do assert(seams[i]>seams[i-1],"two seams drawn at one gap") end
end)

-- Spine text past 100% thickens a Spines box's spines as it does loose
-- ones (their titles grow too); the box stays within a cover's width, so
-- fewer of a long series show. A slipcase's books carry no titles: unchanged.
H.test("Spine text thickens a Spines box's spines; a slipcase's books stay as they were", function()
    local SS=package.loaded["lib/bookshelf_spine_shelf"]
    SS.textThicken=function(scale) local k=(scale or 100)/100; return k>1 and math.min(2,k) or 1 end
    local box=Boxes.box(members(3,"Saga"),"Saga")
    local a=Boxes.geometry(box,BASE,{series_box_style="spines",content_w=2000})
    local b=Boxes.geometry(box,BASE,{series_box_style="spines",content_w=2000,text_scale=150})
    for i,sp in ipairs(b.spines) do
        assert(math.abs(sp.w-a.spines[i].w*1.5)<=1, "a boxed spine did not thicken with the text")
    end
    local long=Boxes.box(members(40,"Saga"),"Saga")
    assert(#Boxes.geometry(long,BASE,{series_box_style="spines",content_w=2000,text_scale=150}).spines
        < #Boxes.geometry(long,BASE,{series_box_style="spines",content_w=2000}).spines,
        "thicker spines did not leave fewer in the box")
    local s1=Boxes.geometry(box,BASE,{content_w=2000})
    local s2=Boxes.geometry(box,BASE,{content_w=2000,text_scale=150})
    H.eq(s2.w,s1.w,"a slipcase changed with the spine text")
    SS.textThicken=nil
end)

H.test("a Spines box shrinks a long name before cutting it, never below the floor", function()
    local function nameOn(n, nm)
        local box=Boxes.box(members(n,nm),nm)
        local shape=Boxes.geometry(box,BASE,SPINES)
        local w=BoxWidget:new{entry={book=box,series_box=shape},width=shape.w,height=300}
        return w.name, shape
    end
    local short,shape=nameOn(8,"Saga")
    H.eq(short.face.size,shape.label_size,"a name that fits keeps the spine-title size")
    local long,lshape=nameOn(2,"A Rather Long Series Name")
    assert(long.face.size<lshape.label_size,"a narrow box kept the full size")
    assert(long.face.size>=8,"the name went below the floor")
end)

-- ── The face-out slipcase ────────────────────────────────────────────────────
local SLIP={content_w=2000}

-- A series' own image (set from its menu, or in the image library's series/
-- folder) is the slipcase's front, in place of the first cover (5.5 report:
-- "I've set several and they're all still showing one of the book covers").
H.test("a series with its own image puts it on the slipcase, the rest keep the first cover", function()
    local saved=package.loaded["lib/bookshelf_image_source"]
    local asked={}
    package.loaded["lib/bookshelf_image_source"]={
        resolveStackImage=function(kind,name) asked[#asked+1]=kind..":"..name
            return name=="Saga" and "/lib/series/Saga.jpg" or nil end,
        imageSizeTag=function() return "600x1200" end,
    }
    local saga=Boxes.box(members(3,"Saga"),"Saga")
    local w=BoxWidget:new{entry={book=saga,series_box=Boxes.geometry(saga,BASE,SLIP)},width=200,height=300}
    H.eq(w.custom_path,"/lib/series/Saga.jpg")
    H.eq(asked[1],"series:Saga","looked up as anything but a series")
    H.eq(w.st_full_h,math.floor(w.st_w*2+0.5),"the sticker did not take the image's own shape")
    local other=Boxes.box(members(3,"Other"),"Other")
    w=BoxWidget:new{entry={book=other,series_box=Boxes.geometry(other,BASE,SLIP)},width=200,height=300}
    H.eq(w.custom_path,nil)
    H.eq(w.st_full_h,math.floor(w.st_w*1.5+0.5),"without an image, the first cover's shape")
    package.loaded["lib/bookshelf_image_source"]=saved
end)


H.test("a slipcase takes a face-out cover's footprint, its places filling the inside", function()
    for _,n in ipairs({1,3,8}) do
        local box=Boxes.box(members(n,"Saga"),"Saga")
        local g=Boxes.geometry(box,BASE,SLIP)
        H.eq(g.style,"slipcase"); H.eq(g.h,BASE.h); H.eq(g.count,n)
        H.eq(#g.spines,n)
        local sum=0
        for i,sp in ipairs(g.spines) do H.eq(sp.member,i); H.eq(sp.x,sum); sum=sum+sp.w end
        H.eq(sum,g.w-2*g.wall,"the places do not fill the inside")
        assert(g.rise>0 and g.front_h+g.rise==g.h)
    end
end)

H.test("a slipcase is as wide as its books, up to a face-out cover", function()
    local two=Boxes.geometry(Boxes.box(members(2,"Saga"),"Saga"),BASE,SLIP)
    assert(two.w<BASE.w, "a two-book slipcase still filled a cover's width")
    local sum=0
    for _,sp in ipairs(two.spines) do sum=sum+sp.w end
    H.eq(two.w,sum+2*two.wall,"the box is not as wide as its books")
    local many=Boxes.geometry(Boxes.box(members(8,"Saga"),"Saga"),BASE,SLIP)
    assert(many.w<=BASE.w, "a slipcase ran past a cover's width")
    local more=Boxes.geometry(Boxes.box(members(20,"Saga"),"Saga"),BASE,SLIP)
    assert(more.w<=BASE.w and more.w>=two.w)
    -- Never thinner than the share of a cover, and wide enough for its name
    -- within the cover's width.
    assert(two.w>=math.floor(BASE.w*Boxes.SLIPCASE_MIN_SHARE), "a slipcase went below its minimum")
    -- A long two-word name wraps to two lines rather than widening the box
    -- to fit it on one; the box fits the longer line.
    local name="Twelvechar Lettersmore"
    local named=Boxes.geometry(Boxes.box(members(2,name),name),BASE,SLIP)
    if Boxes.SLIPCASE_NAME_FIT then
        local size=math.floor(BASE.ref_w_dp*0.5)
        assert(named.name_lines, "a name too long for one line did not wrap")
        H.eq(named.name_lines[1],"Twelvechar"); H.eq(named.name_lines[2],"Lettersmore")
        assert(named.w>=#"Lettersmore"*size, "the slipcase is narrower than its longer line")
        assert(named.w<#name*size, "the box widened for the whole name on one line")
        local one=Boxes.geometry(Boxes.box(members(2,"Saga"),"Saga"),BASE,SLIP)
        H.eq(one.name_lines,nil,"a short name wrapped")
        assert(named.strip_h>one.strip_h, "a two-line name kept a one-line strip")
    end
    local huge=("Long "):rep(20)
    H.eq(Boxes.geometry(Boxes.box(members(2,huge),huge),BASE,SLIP).w,BASE.w,"a long name widened it past a cover")
end)

H.test("a slipcase measures its series name once, not on every build", function()
    if not Boxes.SLIPCASE_NAME_FIT then return end
    local made=0
    local init=Text.init
    Text.init=function(self) made=made+1; return init(self) end
    local name="Measured Once Elsewhere"
    local first=Boxes.geometry(Boxes.box(members(2,name),name),BASE,SLIP)
    assert(made>0, "the name was never measured")
    made=0
    local again=Boxes.geometry(Boxes.box(members(3,name),name),BASE,SLIP)
    H.eq(made,0,"the same name at the same size was measured again")
    H.eq(again.name_lines[1],first.name_lines[1]); H.eq(again.w,first.w)
    -- Another UI font is another measurement.
    local Fonts=package.loaded["lib/bookshelf_fonts"]
    local face=Fonts.getUIFontFace
    Fonts.getUIFontFace=function() return "otherfont" end
    Boxes.geometry(Boxes.box(members(2,name),name),BASE,SLIP)
    Fonts.getUIFontFace=face
    Text.init=init
    assert(made>0, "a changed UI font kept the old font's widths")
end)

H.test("a long series name finds its best break without measuring every one", function()
    if not Boxes.SLIPCASE_NAME_FIT then return end
    local made=0
    local init=Text.init
    Text.init=function(self) made=made+1; return init(self) end
    -- Words of uneven length, so the best break is not the middle word.
    local words={"A","Tale","Of","Extraordinarily","Long","Names","Told","In","Nine"}
    local name=table.concat(words," ")
    local g=Boxes.geometry(Boxes.box(members(2,name),name),BASE,SLIP)
    Text.init=init
    -- The best break by exhaustive search: the shorter longer line, the
    -- earlier break on a tie.
    local best,best_w
    for k=1,#words-1 do
        local a=table.concat(words," ",1,k)
        local b=table.concat(words," ",k+1)
        local lw=math.max(#a,#b)
        if not best_w or lw<best_w then best,best_w={a,b},lw end
    end
    assert(g.name_lines, "a long name did not wrap")
    H.eq(g.name_lines[1],best[1]); H.eq(g.name_lines[2],best[2])
    assert(made<=1+2*3, "measured "..made.." widths for one name; every break is "..(1+2*(#words-1)))
    -- The same break as trying every one, over names of every shape.
    local seed,wrapped=12345,0
    local function rnd(n) seed=(seed*1103515245+12345)%2147483648; return seed%n+1 end
    for case=1,300 do
        local ws={}
        for i=1,rnd(9)+1 do ws[i]=("x"):rep(rnd(14)) end
        ws[1]="n"..case..ws[1]
        local nm=table.concat(ws," ")
        local exp,exp_w
        for k=1,#ws-1 do
            local a=table.concat(ws," ",1,k)
            local b=table.concat(ws," ",k+1)
            local lw=math.max(#a,#b)
            if not exp_w or lw<exp_w then exp,exp_w={a,b},lw end
        end
        local got=Boxes.geometry(Boxes.box(members(2,nm),nm),BASE,SLIP)
        if got.name_lines then
            wrapped=wrapped+1
            H.eq(got.name_lines[1],exp[1],"case "..case.." ("..nm..")")
            H.eq(got.name_lines[2],exp[2],"case "..case.." ("..nm..")")
        end
    end
    assert(wrapped>250, "too few of the names wrapped to test the break: "..wrapped)
end)

H.test("a slipcase of more than eight is filled with eight; its label says how many", function()
    for k in pairs(finished) do finished[k]=nil end
    local box=Boxes.box(members(20,"Saga"),"Saga")
    local g=Boxes.geometry(box,BASE,SLIP)
    H.eq(#g.spines,Boxes.SLIPCASE_SPINES); H.eq(g.count,20)
    for i=1,8 do H.eq(g.spines[i].member,i) end
    local w=BoxWidget:new{entry={book=box,series_box=g},width=g.w,height=300}
    H.eq(w.plus,nil); H.eq(w.count.text,"0\xE2\x80\x8A/\xE2\x80\x8A20"); H.eq(#w.slots,8)
end)

H.test("a slipcase casts its shadow from its books and walls, not one rectangle", function()
    local box=Boxes.box(members(5,"Saga"),"Saga")
    local g=Boxes.geometry(box,BASE,SLIP)
    assert(g.wall_top>0 and g.wall_top<=g.rise, "the walls do not stop below the books' tops")
    local cols=Boxes.shadowColumns(g,100,5)
    H.eq(#cols,3)
    H.eq(cols[1].x,100); H.eq(cols[1].w,g.wall); H.eq(cols[1].h,g.front_h+g.wall_top)
    H.eq(cols[2].x,100+g.wall); H.eq(cols[2].w,g.w-2*g.wall); H.eq(cols[2].h,g.h)
    H.eq(cols[3].x,100+g.w-g.wall); H.eq(cols[3].h,g.front_h+g.wall_top)
end)

H.test("a slipcase paints inside its own rectangle, its books under the front", function()
    for _,n in ipairs({2,8,12}) do
        local box=Boxes.box(members(n,"Saga"),"Saga")
        local g=Boxes.geometry(box,BASE,SLIP)
        local w=BoxWidget:new{entry={book=box,series_box=g},width=g.w,height=320}
        painted_slots={}
        local bb=surface(20,10,g.w,320)
        w:paintTo(bb,20,10)
        H.eq(#painted_slots,math.min(n,8))
        for _,sl in ipairs(painted_slots) do
            H.eq(sl.y,10+320-g.h,"a book does not stand at the box's top")
        end
    end
end)

-- Issue 577: a plain front, no cover or series image on it, chosen per shelf
-- (Series boxes: Plain). The name and read count stay where a picture box
-- prints them; the box keeps its size, so the shelf packs the same.
H.test("a Plain box shows no picture: the name and count stay where they were", function()
    local saved=package.loaded["lib/bookshelf_image_source"]
    local asked=0
    package.loaded["lib/bookshelf_image_source"]={
        resolveStackImage=function() asked=asked+1; return "/lib/series/Saga.jpg" end,
        imageSizeTag=function() return "600x1200" end,
    }
    local box=Boxes.box(members(4,"Saga"),"Saga")
    local pic=Boxes.geometry(box,BASE,SLIP)
    local g=Boxes.geometry(box,BASE,{content_w=2000,series_box_plain=true})
    H.eq(g.plain,true)
    H.eq(pic.plain,nil)
    H.eq(g.w,pic.w,"a plain box changed width, so the shelf would repack")
    H.eq(g.h,pic.h)
    local w=BoxWidget:new{entry={book=box,series_box=g},width=g.w,height=320}
    H.eq(asked,0,"a plain box still looked up the series image")
    H.eq(w.art_cover,nil,"a plain box still built the first cover")
    painted_slots={}
    local bb=surface(20,10,g.w,320)
    w:paintTo(bb,20,10)
    local function labels(rects, plain)
        local name,count
        for _,r in ipairs(rects) do
            if plain then assert(r.what~="cover" and r.what~="art", "a plain box painted a picture") end
            if r.what=="text:Saga" then name=r end
            if type(r.what)=="string" and r.what:find("^text:0") then count=r end
        end
        assert(name and count, "the name or the count is missing")
        return name,count
    end
    local name,count=labels(bb.rects,true)
    local pw=BoxWidget:new{entry={book=box,series_box=pic},width=pic.w,height=320}
    painted_slots={}
    local pbb=surface(20,10,pic.w,320)
    pw:paintTo(pbb,20,10)
    local pname,pcount=labels(pbb.rects,false)
    H.eq(name.x,pname.x,"the plain box's name moved sideways")
    H.eq(name.y,pname.y,"the plain box's name moved up or down")
    H.eq(count.x,pcount.x,"the plain box's count moved sideways")
    H.eq(count.y,pcount.y,"the plain box's count moved up or down")
    package.loaded["lib/bookshelf_image_source"]=saved
end)

-- nativePlan(faces) -> plan(items, opts): SpineShelf.plan compiled over a
-- stub shelf. Every book faces out unless faces is false.
local function nativePlan(faces, hooks)
    local SL=require("lib/bookshelf_spine_layout")
    local shelf={_flattenItems=native_flatten,VIEW_SIN=.2,FACE_GAP_DP=8,
        faceOutSpec=function() return {all=true} end,recentSet=function() end,
        cachedProgress=function() return nil,nil,true end,
        persistProgress=function() end,prefetchFacts=function() end,
        markSeriesHeads=function() end,thicknessPages=function() return 300 end,textThicken=function() return 1 end,
        -- Every book faces out (faceOutSpec above), as SpineShelf.facesOut answers it.
        facesOut=function(_spec,_f,src) return src.filepath ~= nil and faces ~= false end,
        liesFlat=function() return false end,
        -- The real "2 - Title" rule (pure string work).
        seriesPrefix=compile("return function(label, series_num)\n"..assert(shelf_source:match(
            "function SpineShelf%.seriesPrefix%(label, series_num%)\n(.-)\nend")).."\nend",{})(),
        -- SpineShelf.faceOutCover, as plan() sizes a face-out's cover.
        faceOutCover=function(row_h,aspect,ha)
            local Scr=package.loaded.device.screen
            local h=SL.spineHeight(row_h,ha)
            local fh=h-SL.topEdgeHeight(h,ha,Scr:scaleBySize(5))
            if fh<Scr:scaleBySize(24) then fh=Scr:scaleBySize(24) end
            return fh,SL.faceOutWidth(fh,aspect)
        end,
        bookShape=function(look,pages) return look.aspect,look,pages end,
        bookScale=function() return nil end,
        bookLook=function() return {r=90,g=120,b=80,aspect=1.5} end,
    shownLook=function() return {r=90,g=120,b=80,aspect=1.5} end, shownTitle=function(t) return t end, seriesNamedAround=function() return false end,
    }
    for k,v in pairs(hooks or {}) do shelf[k]=v end
    local plan_body=assert(shelf_source:match("function SpineShelf%.plan%(items, opts%)\n(.-)\nend"))
    local pe={SpineShelf=shelf,SpineLayout=SL,Screen=package.loaded.device.screen,
        BookBinding=require("lib/bookshelf_book_binding"),
        Space=package.loaded["lib/bookshelf_space"],_gettime=function() return 0 end,
        _optsKey=function(o) return tostring(o.content_w)..":"..o.row_h end,
        _suffixEntries=function() return nil end,
        _isFavourite=function() return false end,_flushLooks=function() end,
        _hydrate_cache={},_stable_checked={},SCAN_TAGS={},SHOWN_TAGS={},
        logger={dbg=function() end},require=function(name)
            if name=="lib/bookshelf_ornaments" then error("no ornaments in this fixture") end
            if name=="lib/bookshelf_theme_pack" then return {} end
            return require(name)
        end,
    }
    local plan=compile("return function(items,opts)\n"..plan_body.."\nend",pe)()
    return plan
end

H.test("the native planner paginates boxes as single slots and resumes inside compacted groups", function()
    local plan=nativePlan()
    local list={}
    for i=1,10 do list[#list+1]={series_name="Saga "..i,books=members(3,"Saga "..i,"/s"..i)} end
    local items=Boxes.prepare(list)
    local opts={row_h=240,content_w=550,n_rows=2,gap=10,balance=false}
    local p=plan(items,opts)
    H.eq(#p.entries,10); H.eq(#p.rows,2)
    for _,e in ipairs(p.entries) do
        assert(e.series_box and e.face_out)
        H.eq(e.w,e.series_box.w); H.eq(e.h,e.series_box.h)
        assert(e.w<=550 and e.h<=240)
    end
    H.eq(p.next_item,p.rows[2].last+1); H.eq(p.next_skip,0)
    -- Native page-map and visible-page passes must choose the same first page.
    opts.n_rows=math.huge
    local full=plan(items,opts)
    H.eq(full.rows[2].last,p.rows[2].last)
    -- Enough series that the author's boxes run past one page: a box is as
    -- narrow as the spines it holds.
    local raw={kind="author",series_name="Author",books={}}
    for i=1,40 do for _,b in ipairs(members(3,"Saga "..i,"/a"..i)) do raw.books[#raw.books+1]=b end end
    local groups=Boxes.prepare({raw})
    opts.n_rows=2
    p=plan(groups,opts)
    H.eq(p.next_item,1); H.eq(p.next_skip,p.rows[2].last)
    local seen=p.next_skip
    opts.skip=seen
    local next_page=plan(groups,opts)
    H.eq(next_page.entries[1].book,groups[1]._series_display_books[seen+1])
end)

H.test("the plan reads a box's members' stored facts in its one prefetch", function()
    local asked={}
    local plan=nativePlan(nil,{prefetchFacts=function(fps)
        for _,fp in ipairs(fps) do asked[fp]=true end
    end})
    local list={}
    for i=1,4 do list[#list+1]={series_name="Saga "..i,books=members(3,"Saga "..i,"/p"..i)} end
    local items=Boxes.prepare(list)
    plan(items,{row_h=240,content_w=550,n_rows=2,gap=10,balance=false})
    for _,box in ipairs(items) do
        for _,m in ipairs(box.books) do
            assert(asked[m.filepath], "a member's facts were left to one query each: "..m.filepath)
        end
    end
end)

H.test("native row construction routes taps and projected shadows through the series widget", function()
    local box=Boxes.box(members(3,"Saga"),"Saga")
    local shape=Boxes.geometry(box,{w=160,face_h=240,depth=8,h=248},{content_w=800})
    local entry={book=box,item=box,w=shape.w,h=shape.h,series_box=shape,face_out=true}
    local columns
    local shelf={bookLook=function() return {r=90,g=120,b=80} end, shownLook=function() return {r=90,g=120,b=80} end, shownTitle=function(t) return t end, seriesNamedAround=function() return false end,
        plankUnit=function() return 10 end,plankFace=function() return 20 end,
        plankInset=function() return 5 end,plankSurface=function() return 10 end,
        plankDesignWidget=function() end,endMargin=function() return 10 end,
        shadowsEnabled=function() return true end,shadowAssets=function() return true end,
        paintShadowAssets=function(_,_,_,cols) columns=cols; return true end,
    }
    local body=assert(shelf_source:match("function SpineShelf%.rowWidget%(opts%)\n(.-)\nend"))
    local row=compile("return function(opts)\n"..body.."\nend",{
        SpineShelf=shelf,Geom=W,Widget=W,ShelfPlank=W,ShelfBadges=W,SpineBookSlot=W,
        Screen=package.loaded.device.screen,_gettime=function() return 0 end,
        _nightMode=function() return false end,RECESS_HALO_DP=2,RECESS_SIDE_DP=2,
        require=function(name)
            if name=="lib/bookshelf_wallpaper" then return {shadeRect=function() end} end
            if name=="ui/widget/horizontalgroup" or name=="ui/widget/horizontalspan"
                or name=="ui/widget/overlapgroup" then return W end
            return require(name)
        end,
    })()
    local taps=0
    local out=row{plan={entries={entry}},row={first=1,last=1},width=800,height=320,gap=10,
        callbacks={on_series_tap=function(b) H.eq(b,box); taps=taps+1 end}}
    H.eq(out._shelf_badges,nil,"no duplicate section label under the box")
    local tile=out[#out][2]
    H.eq(tile.book,box); H.eq(tile:onTap(),true); H.eq(taps,1)
    out[2]:paintTo({},0,0)
    assert(columns and #columns==3, "a slipcase casts its books and two walls")
    local lead=math.floor((800-shape.w)/2)
    local expected=Boxes.shadowColumns(shape,lead,5)
    H.eq(#columns,#expected)
    for i,col in ipairs(columns) do
        for k,v in pairs(expected[i]) do H.eq(col[k],v) end
    end
end)

H.test("a box inside an author's run stands at the book gap, not the face-out gap (620)", function()
    local plan=nativePlan(false)
    local loose=book(9,nil,"/loose"); loose.series_name=nil
    local raw={kind="author",label="Author",books={}}
    for _,b in ipairs(members(2,"Saga A","/a")) do raw.books[#raw.books+1]=b end
    for _,b in ipairs(members(2,"Saga B","/b")) do raw.books[#raw.books+1]=b end
    raw.books[#raw.books+1]=loose
    local other={kind="author",label="Other",books={book(1,nil,"/o"),book(2,nil,"/o")}}
    other.books[1].series_name, other.books[2].series_name = nil, nil
    local items=Boxes.prepare({raw,other})
    local p=plan(items,{row_h=240,content_w=2000,n_rows=1,gap=3,group_gap=20,balance=false})
    local e=p.entries
    H.eq(#e,5,"two boxes, the loose book, the other author's two books")
    assert(e[1].series_box and e[2].series_box and not e[3].series_box)
    H.eq(e[1].run_idx,e[3].run_idx,"the boxes left the author's run")
    H.eq(e[2].gap_before,3,"box beside box in one author: the face-out gap split the run")
    H.eq(e[3].gap_before,3,"book after a box in one author: the face-out gap split the run")
    H.eq(e[4].gap_before,20,"the author boundary lost its group gap")
    -- On the Series chip a box is its own item and keeps its air.
    local own=plan(Boxes.prepare({{series_name="X",books=members(2,"X","/x")},
        {series_name="Y",books=members(2,"Y","/y")}}),
        {row_h=240,content_w=2000,n_rows=1,gap=3,group_gap=3,balance=false})
    assert(own.entries[2].gap_before>3, "boxes of their own lost the face-out gap")
end)

H.test("a box inside an author's run sits under the author's label; a box of its own gets none (620)", function()
    local box=Boxes.box(members(3,"Saga"),"Saga")
    local shape=Boxes.geometry(box,{w=160,face_h=240,depth=8,h=248},{content_w=800})
    local shelf={bookLook=function() return {r=90,g=120,b=80} end, shownLook=function() return {r=90,g=120,b=80} end, shownTitle=function(t) return t end, seriesNamedAround=function() return false end,
        plankUnit=function() return 10 end,plankFace=function() return 20 end,
        plankInset=function() return 5 end,plankSurface=function() return 10 end,
        plankDesignWidget=function() end,endMargin=function() return 10 end,
        shadowsEnabled=function() return false end,
    }
    local body=assert(shelf_source:match("function SpineShelf%.rowWidget%(opts%)\n(.-)\nend"))
    local row=compile("return function(opts)\n"..body.."\nend",{
        SpineShelf=shelf,Geom=W,Widget=W,ShelfPlank=W,ShelfBadges=W,SpineBookSlot=W,
        Screen=package.loaded.device.screen,_gettime=function() return 0 end,
        _nightMode=function() return false end,RECESS_HALO_DP=2,RECESS_SIDE_DP=2,
        require=function(name)
            if name=="lib/bookshelf_wallpaper" then return {shadeRect=function() end} end
            if name=="ui/widget/horizontalgroup" or name=="ui/widget/horizontalspan"
                or name=="ui/widget/overlapgroup" then return W end
            return require(name)
        end,
    })()
    local author={kind="author",label="Moberg",books=box.books}
    local function badges(item, section)
        local entry={book=box,item=item,run_idx=1,w=shape.w,h=shape.h,series_box=shape,face_out=true,
            section_label=section}
        local out=row{plan={entries={entry}},row={first=1,last=1},width=800,height=320,gap=10,callbacks={}}
        return out._shelf_badges
    end
    local b=badges(author)
    assert(b and b.spans and #b.spans==1, "an author whose books are all in a box lost its label")
    H.eq(b.spans[1].w,shape.w)
    H.eq(badges(box),nil,"a box of its own got a label under its own name")
    local f=badges(box,"Adventure")
    assert(f and f.spans and f.spans[1].label=="Adventure", "a box in a Home folder's run lost the folder's label")
end)

H.test("a box keeps its books' section and never spans two sections (620)", function()
    local function tagged(n, series, label, path)
        local b=book(n,series,path); b.shelf_section, b.shelf_section_path = label, path
        return b
    end
    -- Home folders: sections with paths.
    local out=Boxes.prepare({tagged(1,"Saga","Adventure","/adv"),tagged(2,"Saga","Adventure","/adv"),
        tagged(3,nil,"Adventure","/adv")})
    H.eq(#out,2)
    assert(Boxes.isBox(out[1]))
    H.eq(out[1].shelf_section,"Adventure","the box left its folder's run")
    H.eq(out[1].shelf_section_path,"/adv")
    -- A shelf of shelves' spill: labels, no paths.
    out=Boxes.prepare({tagged(1,"Saga","Shelf A"),tagged(2,"Saga","Shelf A"),
        tagged(3,"Saga","Shelf B"),tagged(4,"Saga","Shelf B")})
    H.eq(#out,2,"one series from two shelves became one box")
    H.eq(out[1].shelf_section,"Shelf A"); H.eq(out[2].shelf_section,"Shelf B")
    assert(out[1]._series_box_key~=out[2]._series_box_key, "two shelves' boxes share a key")
    -- The planner's runs: the box stands in its section's run.
    local runs=native_flatten(Boxes.prepare({tagged(9,nil,"Adventure","/adv"),tagged(1,"Saga","Adventure","/adv"),
        tagged(2,"Saga","Adventure","/adv"),tagged(3,nil,"Adventure","/adv")}))
    H.eq(#runs,3)
    H.eq(runs[1].run_idx,runs[2].run_idx,"the box broke its folder's run")
    H.eq(runs[2].run_idx,runs[3].run_idx,"the box broke its folder's run")
    H.eq(runs[2].section_label,"Adventure")
end)

H.test("a box's sticker is kept between page turns, scaled in C", function()
    local w = io.open("lib/bookshelf_series_box_widget.lua"):read("*a")
    assert(w:find("local kept = _stickers[skey]", 1, true), "the sticker is built on every paint")
    assert(not w:find(":scale(iw, ih)", 1, true), "Blitbuffer:scale (a Lua pixel loop) on the paint path")
    assert(w:find('night and "n" or "d" }, "|")', 1, true), "the night sticker would serve the day")
end)

H.test("a box puts unnumbered books after numbered ones, by title, not file name (587)", function()
    local function ch(file, title, num)
        return {filepath="/m/"..file, filename=file, title=title, series_name="Yotsuba",
            series_num=num, has_cover=true}
    end
    local out = Boxes.prepare{
        ch("z.epub", "Yotsuba 1"), ch("a.epub", "Yotsuba 3"),
        ch("m.epub", "Yotsuba 2"), ch("n.epub", "Omnibus", "1"),
    }
    H.eq(#out, 1)
    local got = {}
    for i, b in ipairs(out[1].books) do got[i] = b.filepath end
    H.eq(table.concat(got, " "), "/m/n.epub /m/z.epub /m/m.epub /m/a.epub")
end)

H.test("a Same size shelf gives every book in a box the same width", function()
    local b=members(3,"Sizes")
    b[1].page_count=80; b[2].page_count=900; b[3].page_count=300
    local box=Boxes.box(b,"Sizes")
    local varied=Boxes.geometry(box,BASE,{content_w=2000})
    H.eq(varied.spines[1].w < varied.spines[2].w, true, "Varied follows the page counts")
    local same=Boxes.geometry(box,BASE,{content_w=2000,same_size=true})
    local w1=same.spines[1].w
    for i=2,#same.spines do
        assert(math.abs(same.spines[i].w-w1)<=1, "book "..i.." is "..same.spines[i].w.." wide, book 1 "..w1)
    end
end)

H.test("an Equal height shelf keeps each boxed book's own thickness", function()
    local b=members(3,"Sizes")
    b[1].page_count=80; b[2].page_count=900; b[3].page_count=300
    local box=Boxes.box(b,"Sizes")
    local varied=Boxes.geometry(box,BASE,{content_w=2000})
    local eqh=Boxes.geometry(box,BASE,{content_w=2000,same_size="height"})
    for i=1,#varied.spines do H.eq(eqh.spines[i].w, varied.spines[i].w, "book "..i) end
end)

H.test("a box keeps its width when painting gives its books a page count", function()
    -- Painting a member's page-count badge writes the sidecar's count onto
    -- the record. A box sized from that read one width before its first
    -- paint and another after: the same page laid out differently when it
    -- was built again (rig: Culture 348px, then 385px, then 348px).
    local box=Boxes.box(members(4,"Saga"),"Saga")
    local before=Boxes.geometry(box,BASE,{content_w=2000}).w
    for _,m in ipairs(box.books) do m.page_count=900 end
    H.eq(Boxes.geometry(box,BASE,{content_w=2000}).w,before,"the paint moved the box")
    -- A count the book had when the box was made still sizes it.
    local counted=members(4,"Saga")
    for _,m in ipairs(counted) do m.page_count=900 end
    H.eq(Boxes.geometry(Boxes.box(counted,"Saga"),BASE,{content_w=2000}).w>before,true,
        "a counted box is no thicker than an uncounted one")
end)

H.test("a count a paint left on a book's record does not size its box", function()
    local plain=Boxes.box(members(4,"Saga"),"Saga")
    local base=Boxes.geometry(plain,BASE,{content_w=2000}).w
    local painted=members(4,"Saga")
    for _,m in ipairs(painted) do m.page_count=900; m._page_src="paint" end
    H.eq(Boxes.geometry(Boxes.box(painted,"Saga"),BASE,{content_w=2000}).w,base,
        "a box made after its books were painted sized from the paint's counts")
end)

-- A source's series whose count is not known yet (MangaDex, before a long
-- title is opened) prints no count rather than a wrong one.
H.test("a box whose count is unknown prints none", function()
    local HAIR = "\xE2\x80\x8A"
    H.eq(BoxWidget.countText({ source_series = true, book_count = 7, finished_count = 2, books = {} }),
        "2" .. HAIR .. "/" .. HAIR .. "7")
    H.eq(BoxWidget.countText({ source_series = true, count_unknown = true, finished_count = 0,
        books = { {}, {} } }), "")
end)

-- Issue 639: a box whose books are all read fades as a finished book does,
-- on the spine shelves' Fade finished books switch (no setting of its own).
-- Read means what the printed count says: n / n.
local function readAll(box, n)
    for k in pairs(finished) do finished[k]=nil end
    for i=1,(n or #box.books) do finished[box.books[i].filepath]=true end
end
local function fadeSwitch(covers, spines)
    settings.finished_fade_enabled, settings.finished_fade_spines = covers, spines
end

H.test("a box fades when every book in it is read, on Fade finished books for spine shelves (639)", function()
    local box=Boxes.box(members(3,"Fade"),"Fade")
    local g=Boxes.geometry(box,BASE,SLIP)
    local function faded() return BoxWidget:new{entry={book=box,series_box=g},width=g.w,height=300}._faded end
    readAll(box)
    fadeSwitch(nil,nil)
    H.eq(faded(),false,"faded with the switch never touched (off by default)")
    fadeSwitch(true,nil)
    H.eq(faded(),true,"an untouched spine switch follows the covers one")
    fadeSwitch(true,false)
    H.eq(faded(),false,"faded with the spine switch off")
    fadeSwitch(nil,true)
    H.eq(faded(),true,"the spine switch alone fades it")
    local w=BoxWidget:new{entry={book=box,series_box=g},width=g.w,height=300}
    H.eq(w.count.text,"3\xE2\x80\x8A/\xE2\x80\x8A3","the count is the one the fade read")
    readAll(box,2)
    H.eq(faded(),false,"faded with a book unread")
    -- A source's series with no count printed never fades, read or not.
    readAll(box)
    box.source_series, box.count_unknown = true, true
    w=BoxWidget:new{entry={book=box,series_box=g},width=g.w,height=300}
    H.eq(w._faded,false,"a series with no count printed faded")
    H.eq(w.count.text,"")
    box.source_series, box.count_unknown = nil, nil
    -- A source's own counts, as printed.
    H.eq(BoxWidget.allRead({source_series=true,book_count=7,finished_count=7,books={}}),true)
    H.eq(BoxWidget.allRead({source_series=true,book_count=7,finished_count=6,books={}}),false)
    H.eq(BoxWidget.allRead({source_series=true,count_unknown=true,book_count=2,finished_count=2,books={}}),false)
    -- Nothing in it is nothing read.
    H.eq(BoxWidget.allRead({books={}}),false,"an empty box counts as read")
    fadeSwitch(nil,nil); readAll(box,0)
end)

H.test("a faded box copies what is behind it before it paints and mixes it back after (639)", function()
    local SeeThrough=require("lib/bookshelf_see_through")
    local take,put=SeeThrough.take,SeeThrough.put
    local had_cp=package.loaded["lib/bookshelf_cover_progress"]
    local had_dl=package.loaded["lib/bookshelf_downloaded_mark"]
    -- The real one loads KOReader's UI; the box asks it only for the strength.
    package.loaded["lib/bookshelf_cover_progress"]=had_cp or {FADE_STRENGTH=0.6}
    -- The downloaded tick, so its place in the order shows.
    package.loaded["lib/bookshelf_downloaded_mark"]={wanted=function() return true end}
    W.downloadedTickWidget=function()
        local t={}
        function t:paintTo(bb,x,y) bb:paintRect(x,y,1,1,"tick") end
        return t
    end
    local calls
    SeeThrough.take=function(bb,x,y,w,h)
        calls[#calls+1]={op="take",at=#bb.rects,x=x,y=y,w=w,h=h}
        return {keep=true}
    end
    SeeThrough.put=function(keep,bb,strength)
        calls[#calls+1]={op="put",at=#bb.rects,keep=keep,strength=strength}
        return true
    end
    local ok,err=pcall(function()
        fadeSwitch(nil,true)
        for _,style in ipairs({
            {name="Cover",opts={content_w=2000}},
            {name="Plain",opts={content_w=2000,series_box_plain=true}},
            {name="Spines",opts={series_box_style="spines",content_w=900}},
        }) do
            local box=Boxes.box(members(4,"Fade"),"Fade")
            local g=Boxes.geometry(box,BASE,style.opts)
            readAll(box)
            local w=BoxWidget:new{entry={book=box,series_box=g},width=g.w,height=320}
            H.eq(w._faded,true,style.name)
            calls={}; painted_slots={}
            local bb=surface(20,10,g.w,320)
            w:paintTo(bb,20,10)
            H.eq(#calls,2,style.name..": one copy and one mix")
            local c,m=calls[1],calls[2]
            H.eq(c.op,"take",style.name); H.eq(m.op,"put",style.name)
            H.eq(c.at,0,style.name..": copied after the box began painting")
            H.eq(c.x,20,style.name); H.eq(c.y,10+320-g.h,style.name)
            H.eq(c.w,g.w,style.name); H.eq(c.h,g.h,style.name)
            assert(m.at>0,style.name..": mixed back before the box painted")
            H.eq(m.keep.keep,true,style.name..": mixed back something it did not copy")
            H.eq(m.strength,0.6,style.name)
            H.eq(m.at,#bb.rects-1,style.name..": the box painted after the mix")
            H.eq(bb.rects[#bb.rects].what,"tick",style.name..": the tick is not last, over the fade")
            -- One book unread: solid, nothing copied.
            readAll(box,3)
            w=BoxWidget:new{entry={book=box,series_box=g},width=g.w,height=320}
            H.eq(w._faded,false,style.name)
            calls={}; painted_slots={}
            w:paintTo(surface(20,10,g.w,320),20,10)
            H.eq(#calls,0,style.name..": a box with a book unread was faded")
        end
    end)
    SeeThrough.take,SeeThrough.put=take,put
    package.loaded["lib/bookshelf_cover_progress"]=had_cp
    package.loaded["lib/bookshelf_downloaded_mark"]=had_dl
    W.downloadedTickWidget=nil
    fadeSwitch(nil,nil)
    for k in pairs(finished) do finished[k]=nil end
    assert(ok,err)
end)

-- Cover display > Show count on series boxes: on unless switched off.
H.test("the switch hides the count on a box and beside a flat series' name", function()
    local box=Boxes.box(members(3,"Count"),"Count")
    local g=Boxes.geometry(box,BASE,SLIP)
    local function made() return BoxWidget:new{entry={book=box,series_box=g},width=g.w,height=300} end
    readAll(box,1)
    H.eq(Boxes.showCount(),true,"the count is off with the switch never touched")
    H.eq(made().count.text,"1\xE2\x80\x8A/\xE2\x80\x8A3")
    H.eq(Boxes.flatSuffix(box)," \xC2\xB7 3")
    settings.series_box_count=false
    local ok,err=pcall(function()
        H.eq(made().count.text,"","the box still prints its count")
        H.eq(Boxes.flatSuffix(box),nil,"the flat series still gives its count")
        -- Read through, it fades all the same.
        readAll(box); fadeSwitch(nil,true)
        H.eq(made()._faded,true,"hiding the count stopped the fade")
        readAll(box,2)
        H.eq(made()._faded,false,"faded with a book unread")
    end)
    settings.series_box_count=nil; fadeSwitch(nil,nil); readAll(box,0)
    assert(ok,err)
end)

H.test("a flat series on a source gives the source's own count", function()
    H.eq(Boxes.flatSuffix({book_count=12,books={{},{}}})," \xC2\xB7 12")
    H.eq(Boxes.flatSuffix({books={{},{}}})," \xC2\xB7 2")
end)

H.test("the switch sits with the stack count rows, and the shelf edge uses it", function()
    local body=source("bookshelf_settings"):match("function Settings:_coverDisplaySubItems%(%)(.-)\nfunction Settings:")
    local fmt=body:find('_("Stack count format") .. ": "',1,true)
    local row=body:find('_("Show count on series boxes")',1,true)
    local open=body:find('_("Cover opening effect")',1,true)
    assert(fmt and row and open and fmt<row and row<open,"the row is not after Stack count format")
    assert(body:sub(row,open):find('save("series_box_count"',1,true),"the row does not save the switch")
    assert(shelf_source:find("SeriesBoxes.flatSuffix(it)",1,true)
        or shelf_source:find('require("lib/bookshelf_series_boxes").flatSuffix(it)',1,true),
        "a flat series' label does not ask the switch")
end)

H.finish()
