-- SPDX-License-Identifier: AGPL-3.0-only
local Widget = require("ui/widget/container/widgetcontainer")
local UI = require("ui/uimanager")
local Menu = require("ui/widget/menu")
local Info = require("ui/widget/infomessage")
local Confirm = require("ui/widget/confirmbox")
local Input = require("ui/widget/inputdialog")
local Network = require("ui/network/manager")
local Archive = require("ffi/archiver")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local Event = require("ui/event")
local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local http = require("socket.http")
local socketutil = require("socketutil")
local util = require("util")

local site = "https://www.mangaworld.me"
local library = DataStorage:getDataDir() .. "/manga-online"
local Manga = Widget:extend{ name = "mangaonline", is_doc_only = false }

local function get(url, limit, referer)
    local chunks, total = {}, 0
    socketutil:set_timeout(10, 30)
    local ok, result, status = pcall(http.request, {
        url = url,
        redirect = false,
        headers = { ["Accept-Encoding"] = "identity", Referer = referer },
        sink = function(chunk, err)
            if err then return nil, err end
            if chunk then
                total = total + #chunk
                if total > limit then return nil, "Risposta troppo grande" end
                chunks[#chunks + 1] = chunk
            end
            return 1
        end,
    })
    socketutil:reset_timeout()
    if not ok or not result or tonumber(status) ~= 200 then
        error("Richiesta a MangaWorld non riuscita (" ..
            tostring(ok and (status or result) or "errore di rete") .. ").", 0)
    end
    return table.concat(chunks)
end

local function attribute(tag, name)
    return tag:match("%s" .. name .. '%s*=%s*"([^"]*)"')
        or tag:match("%s" .. name .. "%s*=%s*'([^']*)'")
end

local function clean(text)
    return util.htmlEntitiesToUtf8((text:gsub("<[^>]+>", " "):gsub("%s+", " ")
        :gsub("^%s+", ""):gsub("%s+$", "")))
end

local function mangaPath(url)
    local path = url:match("^https://www%.mangaworld%.me(/manga/[^?#%s]+)")
        or url:match("^https://mangaworld%.me(/manga/[^?#%s]+)")
        or url:match("^(/manga/[^?#%s]+)")
    if path and (path:match("^/manga/%d+/[%w%-]+/?$")
        or path:match("^/manga/%d+/[%w%-]+/read/[%w%-]+/?$")) then
        return (path:gsub("/$", ""))
    end
end

local function openBook(path)
    require("apps/reader/readerui"):showReader(path)
end

local function showList(title, items)
    local menu
    menu = Menu:new{
        title = title,
        item_table = items,
        is_borderless = true,
        is_popout = false,
        onMenuSelect = function(_, item) item.action(menu) end,
    }
    UI:show(menu)
end

local function offlineFolder()
    if lfs.attributes(library, "mode") ~= "directory" then
        local ok = lfs.mkdir(library)
        if not ok then error("Impossibile creare la cartella dei manga.", 0) end
    end
end

local function online(message, action)
    Network:runWhenOnline(function()
        local info = Info:new{ text = message }
        UI:show(info)
        UI:forceRePaint()
        UI:nextTick(function()
            local ok, after = pcall(action)
            UI:close(info)
            if not ok then
                UI:show(Info:new{ text = tostring(after) })
            elseif after then
                after()
            end
        end)
    end)
end


local function favoriteList()
    return G_reader_settings:readSetting("mangaonline_favorites") or {}
end

local function saveFavorites(favorites)
    G_reader_settings:saveSetting("mangaonline_favorites", favorites)
    G_reader_settings:flush()
end

local function seriesTitle(path)
    return (path:match("[^/]+$"):gsub("-", " "))
end

function Manga:addFavorite(path, title)
    local favorites = favoriteList()
    if not favorites[path] then
        local current = G_reader_settings:readSetting("mangaonline_last_chapter")
        favorites[path] = {
            title = title or seriesTitle(path),
            last = current and current.series == path and current.chapter or nil,
            last_label = current and current.series == path and current.label or nil,
        }
        saveFavorites(favorites)
    end
    UI:show(Info:new{ text = "Serie salvata nei preferiti.", timeout = 2 })
end

function Manga:showFavorites()
    local items = {}
    for path, favorite in pairs(favoriteList()) do
        items[#items + 1] = {
            text = favorite.title,
            action = function(menu) UI:close(menu); self:showFavorite(path) end,
        }
    end
    table.sort(items, function(a, b) return a.text:lower() < b.text:lower() end)
    if #items == 0 then
        UI:show(Info:new{ text = "Apri una serie e scegli «Aggiungi ai preferiti»." })
        return
    end
    showList("Preferiti", items)
end

function Manga:showFavorite(path)
    local favorite = favoriteList()[path]
    if not favorite then return end
    local items = {}
    if favorite.last then
        items[#items + 1] = {
            text = favorite.last_label and "Riprendi · " .. favorite.last_label or "Riprendi la lettura",
            action = function(menu)
                self:readChapter(favorite.last, menu, favorite.last_label, favorite.title)
            end,
        }
    end
    items[#items + 1] = {
        text = "Elenco capitoli",
        action = function(menu) UI:close(menu); self:browse(path, favorite.title) end,
    }
    items[#items + 1] = {
        text = "Rimuovi dai preferiti",
        action = function(menu)
            UI:show(Confirm:new{
                text = "Rimuovere «" .. favorite.title .. "» dai preferiti?",
                ok_callback = function()
                    local favorites = favoriteList()
                    favorites[path] = nil
                    saveFavorites(favorites)
                    UI:close(menu)
                    self:showFavorites()
                end,
            })
        end,
    }
    showList(favorite.title, items)
end

function Manga:search(query, page)
    local location = "/archive?keyword=" .. util.urlEncode(query)
    if page then location = location .. "&page=" .. page end
    online("Cerco su MangaWorld…", function()
        local html = get(site .. location, 4 * 1024 * 1024)
        local items, seen = {}, {}
        for tag, body in html:gmatch("(<h3%s[^>]*>)(.-)</h3%s*>") do
            local classes = " " .. (attribute(tag, "class") or "") .. " "
            if classes:find("%scard%-title%s") then
                local link = body:match("<a%s[^>]*>")
                local target = link and mangaPath(attribute(link, "href") or "")
                local title = clean(body)
                if target and not seen[target] and title ~= "" then
                    seen[target] = true
                    items[#items + 1] = {
                        text = title,
                        action = function(menu) UI:close(menu); self:browse(target, title) end,
                    }
                end
            end
        end
        if #items == 0 then error("Nessuna serie trovata per «" .. query .. "».", 0) end
        local next_page = (page or 1) + 1
        for tag in html:gmatch("<a%s[^>]*>") do
            local href = attribute(tag, "href") or ""
            local number = tonumber(href:match("[?&]page=(%d+)"))
            if href:find("/archive?", 1, true) and number == next_page then
                items[#items + 1] = {
                    text = "Pagina successiva",
                    action = function() self:search(query, next_page) end,
                }
                break
            end
        end
        return function() showList("Risultati · " .. query, items) end
    end)
end

local function chapterImages(html)
    local images, seen = {}, {}
    for tag in html:gmatch("<img%s[^>]*>") do
        local classes = " " .. (attribute(tag, "class") or "") .. " "
        if classes:find("%sreader%-page%s") then
            local url = attribute(tag, "data-src") or attribute(tag, "src")
            if url then url = util.htmlEntitiesToUtf8(url) end
            if url and url:match("^https://cdn%.mangaworld%.me/chapters/") and not seen[url] then
                seen[url] = true
                images[#images + 1] = url
            end
        end
    end
    if #images == 0 then error("Nessuna pagina trovata nel capitolo.", 0) end
    return images
end

local function extension(data)
    if data:sub(1, 8) == "\137PNG\r\n\26\n" then return "png" end
    if data:sub(1, 3) == "\255\216\255" then return "jpg" end
    if data:sub(1, 4) == "RIFF" and data:sub(9, 12) == "WEBP" then return "webp" end
    if data:sub(1, 6) == "GIF87a" or data:sub(1, 6) == "GIF89a" then return "gif" end
end

local function applyCover(file, series, reader)
    if DocSettings:findCustomCoverFile(file) then return end
    offlineFolder()
    local prefix = library .. "/cover-" .. assert(series:match("^/manga/(%d+)/"))
    local image
    for _, ext in ipairs({ "jpg", "png", "webp" }) do
        if lfs.attributes(prefix .. "." .. ext, "mode") == "file" then
            image = prefix .. "." .. ext
            break
        end
    end
    if not image then
        local html = get(site .. series, 4 * 1024 * 1024)
        local url
        for tag in html:gmatch("<meta%s[^>]*>") do
            if attribute(tag, "property") == "og:image" then
                url = attribute(tag, "content")
                break
            end
        end
        if not url or not url:match("^https://cdn%.mangaworld%.me/mangas/") then
            error("Copertina della serie non trovata su MangaWorld.", 0)
        end
        local data = get(util.htmlEntitiesToUtf8(url), 8 * 1024 * 1024, site .. series)
        local ext = extension(data)
        if ext ~= "jpg" and ext ~= "png" and ext ~= "webp" then
            error("Formato della copertina non supportato.", 0)
        end
        image = prefix .. "." .. ext
        local partial = image .. ".part"
        local handle = assert(io.open(partial, "wb"))
        local written, write_error = handle:write(data)
        local closed, close_error = handle:close()
        if not written or not closed then
            os.remove(partial)
            error(write_error or close_error or "Impossibile salvare la copertina.", 0)
        end
        local renamed, rename_error = os.rename(partial, image)
        if not renamed then os.remove(partial); error(rename_error, 0) end
    end
    assert(DocSettings:flushCustomCover(file, image), "Impossibile impostare la copertina.")
    if reader and reader.doc_settings then reader.doc_settings:getCustomCoverFile(true) end
    UI:broadcastEvent(Event:new("InvalidateMetadataCache", file))
    UI:broadcastEvent(Event:new("BookMetadataChanged"))
end

local function resolveSeries(slug)
    local query = (slug:gsub("-", " "))
    local html = get(site .. "/archive?keyword=" .. util.urlEncode(query), 4 * 1024 * 1024)
    for tag in html:gmatch("<a%s[^>]*>") do
        local target = mangaPath(attribute(tag, "href") or "")
        if target and target:match("^/manga/%d+/([^/]+)$") == slug then
            return target
        end
    end
    error("Serie non trovata. Riapri il capitolo dall’elenco della serie in mangaonline.", 0)
end

function Manga:downloadCurrentCover(file, slug, series)
    online("Scarico la copertina…", function()
        applyCover(file, series or resolveSeries(slug), self.ui)
        return function() UI:show(Info:new{ text = "Copertina salvata.", timeout = 2 }) end
    end)
end

function Manga:readChapter(path, menu, label, title)
    local slug, id = path:match("/manga/%d+/([^/]+)/read/([^/]+)")
    local file = library .. "/" .. slug .. "-" .. id .. ".cbz"
    local series = path:match("^(.-)/read/")
    local function finish()
        local current = { file = file, series = series, chapter = path, label = label,
            title = title or seriesTitle(series) }
        G_reader_settings:saveSetting("mangaonline_last_chapter", current)
        local favorites = favoriteList()
        local favorite = favorites[series]
        if favorite then
            if favorite.last ~= path then favorite.last_label = nil end
            favorite.last = path
            favorite.last_label = label or favorite.last_label
            saveFavorites(favorites)
        else
            G_reader_settings:flush()
        end
        if menu then UI:close(menu) end
        openBook(file)
    end
    if lfs.attributes(file, "mode") == "file" then finish(); return end

    online("Scarico il capitolo…", function()
        local chapter = site .. path .. "?style=list"
        local images = chapterImages(get(chapter, 4 * 1024 * 1024))
        offlineFolder()
        local writer = Archive.Writer:new()
        local partial = file .. ".part"
        local ok, err = pcall(function()
            assert(writer:open(partial, "zip"), "Impossibile creare il CBZ.")
            writer:setZipCompression("store")
            for index, image in ipairs(images) do
                local data = get(image, 16 * 1024 * 1024, chapter)
                local ext = extension(data)
                if not ext then error("Immagine non valida alla pagina " .. index .. ".", 0) end
                assert(writer:addFileFromMemory(("%05d.%s"):format(index, ext), data),
                    "Impossibile scrivere la pagina " .. index .. ".")
            end
        end)
        writer:close()
        if ok then ok, err = os.rename(partial, file) end
        if not ok then os.remove(partial); error(err, 0) end
        local cover_ok, cover_error = pcall(applyCover, file, series)
        if not cover_ok then logger.warn("mangaonline: copertina", cover_error) end
        return finish
    end)
end

function Manga:browse(path, title)
    online("Carico MangaWorld…", function()
        local html = get(site .. path, 4 * 1024 * 1024)
        local items, seen = {}, {}
        local seriesOnly = path == "/"
        local name = title
        if not seriesOnly and not name then
            local heading = html:match("<h1[^>]*>(.-)</h1%s*>")
            name = heading and clean(heading) or seriesTitle(path)
        end
        for attrs, body in html:gmatch("<a%s([^>]+)>(.-)</a%s*>") do
            local target = mangaPath(attribute(" " .. attrs, "href") or "")
            if target and not seen[target] then
                local label = clean(body)
                local isChapter = target:find("/read/", 1, true) ~= nil
                local belongs = target:sub(1, #path + 6) == path .. "/read/"
                local chapterLabel = label:match("^[Vv]ol") or label:match("^Capitolo%s+%d")
                if (seriesOnly and not isChapter and label ~= "")
                    or (not seriesOnly and belongs and chapterLabel) then
                    seen[target] = true
                    items[#items + 1] = {
                        text = label,
                        action = function(menu)
                            if isChapter then self:readChapter(target, menu, label, name)
                            else UI:close(menu); self:browse(target, label) end
                        end,
                    }
                end
            end
        end
        if #items == 0 then error("Nessun risultato trovato su MangaWorld.", 0) end
        if not seriesOnly and not favoriteList()[path] then
            table.insert(items, 1, {
                text = "Aggiungi ai preferiti",
                action = function() self:addFavorite(path, name) end,
            })
        end
        return function() showList(seriesOnly and "Serie su MangaWorld" or name, items) end
    end)
end

function Manga:prompt(title, button, callback)
    local dialog
    dialog = Input:new{
        title = title,
        input = "",
        buttons = {{
            { text = "Annulla", callback = function() UI:close(dialog) end },
            { text = button, is_enter_default = true, callback = function()
                local value = dialog:getInputText():match("^%s*(.-)%s*$")
                if value ~= "" then UI:close(dialog); callback(value) end
            end },
        }},
    }
    UI:show(dialog)
    dialog:onShowKeyboard()
end

function Manga:openLink()
    self:prompt("Link MangaWorld della serie o del capitolo", "Apri", function(value)
        local path = mangaPath(value)
        if not path then
            UI:show(Info:new{ text = "Inserisci il link di una serie o di un capitolo di MangaWorld." })
        elseif path:find("/read/", 1, true) then
            self:readChapter(path)
        else
            self:browse(path)
        end
    end)
end

function Manga:showOffline()
    local items = {}
    if lfs.attributes(library, "mode") == "directory" then
        for name in lfs.dir(library) do
            local path = library .. "/" .. name
            if name:match("%.cbz$") and lfs.attributes(path, "mode") == "file" then
                items[#items + 1] = { text = name:sub(1, -5), action = function(menu)
                    UI:close(menu)
                    openBook(path)
                end }
            end
        end
    end
    table.sort(items, function(a, b) return a.text < b.text end)
    if #items == 0 then UI:show(Info:new{ text = "Nessun capitolo scaricato." }); return end
    showList("Capitoli scaricati", items)
end

function Manga:init()
    self.ui.menu:registerToMainMenu(self)
end

local function addFileManagerTab(items, actions)
    local ok, order = pcall(require, "ui/elements/filemanager_menu_order")
    local tabs = ok and type(order) == "table" and order["KOMenu:menu_buttons"]
    if type(tabs) ~= "table" then return false end

    local tab_id = "mangaonline_tab"
    local insert_at = #tabs + 1
    for index, tab in ipairs(tabs) do
        if tab == tab_id then
            insert_at = nil
            break
        elseif tab == "setting" then
            insert_at = index
        end
    end
    if insert_at then table.insert(tabs, insert_at, tab_id) end

    items[tab_id] = { icon = "appbar.pageview", text = "mangaonline" }
    local action_order = {}
    for index, action in ipairs(actions) do
        local id = tab_id .. "_" .. index
        items[id] = action
        action_order[index] = id
    end
    order[tab_id] = action_order
    return true
end

function Manga:addToMainMenu(items)
    local menu = {
        { text = "Serie aggiornate su MangaWorld", callback = function() self:browse("/") end },
        { text = "Cerca manga", callback = function()
            self:prompt("Cerca per titolo", "Cerca", function(query) self:search(query) end)
        end },
        { text = "Preferiti", callback = function() self:showFavorites() end },
        { text = "Apri un link MangaWorld", callback = function() self:openLink() end },
        { text = "Capitoli scaricati", callback = function() self:showOffline() end },
    }
    local current = G_reader_settings:readSetting("mangaonline_last_chapter")
    if current and self.ui.document and current.file == self.ui.document.file
        and not favoriteList()[current.series] then
        table.insert(menu, 1, {
            text = "Aggiungi la serie ai preferiti",
            callback = function() self:addFavorite(current.series, current.title) end,
        })
    end
    local file = self.ui.document and self.ui.document.file
    local prefix = library .. "/"
    local slug = file and file:sub(1, #prefix) == prefix
        and file:sub(#prefix + 1):match("^([%w%-]+)%-[%w]+%.cbz$")
    if slug then
        local series = current and current.file == file and current.series
        table.insert(menu, 1, {
            text = "Scarica la copertina della serie",
            enabled_func = function() return not DocSettings:findCustomCoverFile(file) end,
            callback = function() self:downloadCurrentCover(file, slug, series) end,
        })
    end
    if not self.ui.document and addFileManagerTab(items, menu) then return end
    items.mangaonline = {
        text = "mangaonline",
        sorting_hint = "more_tools",
        sub_item_table = menu,
    }
end

return Manga
