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
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local http = require("socket.http")
local socketutil = require("socketutil")
local util = require("util")

local function checkbox(label, checked)
    return (checked and "☑ " or "☐ ") .. label
end

local function showList(title, items, back, current_item)
    local rows = {}
    for _, item in ipairs(items) do
        rows[#rows + 1] = item
        if item == current_item then rows.current = #rows end
    end
    local menu
    menu = Menu:new{
        title = title,
        item_table = rows,
        title_bar_left_icon = "back.top",
        onLeftButtonTap = function()
            UI:close(menu)
            if back then back() end
            return true
        end,
        is_borderless = true,
        is_popout = false,
        onMenuSelect = function(_, item) item.action(menu) end,
    }
    UI:show(menu)
end

local function prompt(title, button, callback, initial, back)
    local dialog
    dialog = Input:new{
        title = title,
        input = initial or "",
        buttons = {{
            { text = "←", callback = function()
                UI:close(dialog)
                if back then back() end
            end },
            { text = button, is_enter_default = true, callback = function()
                local value = dialog:getInputText():match("^%s*(.-)%s*$")
                if value ~= "" then UI:close(dialog); callback(value) end
            end },
        }},
    }
    UI:show(dialog)
    dialog:onShowKeyboard()
end

local libraryHistoryKey = "mangaonline_home_history"
local autoDeletePreviousKey = "mangaonline_auto_delete_previous"

local function autoDeletePrevious()
    return G_reader_settings:readSetting(autoDeletePreviousKey) ~= false
end

local function rememberHome(source, slug, file, title, label, chapter)
    local history = G_reader_settings:readSetting(libraryHistoryKey) or {}
    history[source.id] = history[source.id] or {}
    local old = history[source.id][slug] or {}
    history[source.id][slug] = {
        file = file, title = title or old.title, label = label, chapter = chapter,
        time = os.time(),
    }
    G_reader_settings:saveSetting(libraryHistoryKey, history)
end

local function newCatalog(source, ui)
    local site = source.origin
    local media = source.media
    local library = DataStorage:getDataDir() .. "/manga-online"
    local suffix = source.id == "default" and "" or "_" .. source.id
    if suffix ~= "" then library = library .. "/source-" .. source.id end
    local favorites_key = "mangaonline_favorites" .. suffix
    local last_key = "mangaonline_last_chapter" .. suffix
    local Manga = { ui = ui, source = source, origin = site, media = media }

    local transientNetworkErrors = {
        wantread = true, wantwrite = true, timeout = true, ["sink timeout"] = true, closed = true,
    }

    local function get(url, limit, referer)
        local failure
        for attempt = 1, 2 do
            local chunks, total = {}, 0
            local deadline = os.time() + (attempt == 1 and 45 or 60)
            socketutil:set_timeout(attempt == 1 and 15 or 30, attempt == 1 and 45 or 60)
            local ok, result, status = pcall(http.request, {
                url = url,
                redirect = false,
                headers = { ["Accept-Encoding"] = "identity", Referer = referer },
                sink = function(chunk, err)
                    if err then return nil, err end
                    if chunk then
                        if os.time() > deadline then return nil, "sink timeout" end
                        total = total + #chunk
                        if total > limit then return nil, "Risposta troppo grande" end
                        chunks[#chunks + 1] = chunk
                    end
                    return 1
                end,
            })
            socketutil:reset_timeout()
            if ok and result and tonumber(status) == 200 then return table.concat(chunks) end
            failure = ok and (status or result) or result
            if not transientNetworkErrors[failure] or attempt == 2 then break end
            logger.warn("mangaonline: nuovo tentativo HTTPS", failure)
        end
        local host = url:match("^https://([^/]+)")
        local resource = url:match("^https://[^/]+/([^/?]+)")
        local stage = (resource == "chapters" and "immagine del capitolo")
            or (resource == "mangas" and "copertina") or "pagina della fonte"
        local reason = transientNetworkErrors[failure] and "connessione scaduta o interrotta"
            or "richiesta non riuscita"
        error(stage .. " (" .. host .. "): " .. reason .. " · " .. tostring(failure), 0)
    end

    local function attribute(tag, name)
        name = name:gsub("(%W)", "%%%1")
        return tag:match("%s" .. name .. '%s*=%s*"([^"]*)"')
            or tag:match("%s" .. name .. "%s*=%s*'([^']*)'")
    end

    local function clean(text)
        return util.htmlEntitiesToUtf8((text:gsub("<[^>]+>", " "):gsub("%s+", " ")
            :gsub("^%s+", ""):gsub("%s+$", "")))
    end

    local function mangaPath(url)
        local host, path = url:match("^https://([^/]+)(/[^?#%s]+)")
        if host then
            local expected = site:sub(9)
            if host:lower():gsub("^www%.", "") ~= expected:gsub("^www%.", "") then return end
        else
            path = url:match("^(/manga/[^?#%s]+)")
        end
        if path and (path:match("^/manga/%d+/[%w%-]+/?$")
            or path:match("^/manga/%d+/[%w%-]+/read/[%w%-]+/?$")) then
            return (path:gsub("/$", ""))
        end
    end

    local function mediaUrl(url, prefix)
        if not url then return end
        if url:sub(1, #prefix) == prefix then return media .. url end
        if url:sub(1, #media + #prefix) == media .. prefix then return url end
    end

    local function openBook(path)
        require("apps/reader/readerui"):showReader(path)
    end

    local function offlineFolder()
        if lfs.attributes(library, "mode") ~= "directory" then
            util.makePath(library)
            if lfs.attributes(library, "mode") ~= "directory" then
                error("Impossibile creare la cartella dei manga.", 0)
            end
        end
    end

    local function online(message, action)
        if not source.enabled then
            UI:show(Info:new{ text = "Fonte disattivata." })
            return
        end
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


    function Manga:currentChapter()
        return G_reader_settings:readSetting(last_key)
    end

    function Manga:canFavorite(current)
        local favorites = G_reader_settings:readSetting(favorites_key) or {}
        return current and not favorites[current.series]
    end

    local function favoriteList()
        return G_reader_settings:readSetting(favorites_key) or {}
    end

    local function saveFavorites(favorites)
        G_reader_settings:saveSetting(favorites_key, favorites)
        G_reader_settings:flush()
    end

    local function seriesTitle(path)
        return (path:match("[^/]+$"):gsub("-", " "))
    end

    function Manga:addFavorite(path, title)
        local favorites = favoriteList()
        if not favorites[path] then
            local current = G_reader_settings:readSetting(last_key)
            favorites[path] = {
                title = title or seriesTitle(path),
                last = current and current.series == path and current.chapter or nil,
                last_label = current and current.series == path and current.label or nil,
            }
            saveFavorites(favorites)
        end
        UI:show(Info:new{ text = "Serie salvata nei preferiti.", timeout = 2 })
    end

    local function removeFavorite(path, title, refresh)
        UI:show(Confirm:new{
            text = "Rimuovere «" .. title .. "» dai preferiti? I capitoli scaricati resteranno sul dispositivo.",
            ok_text = "Rimuovi",
            ok_callback = function()
                local favorites = favoriteList()
                favorites[path] = nil
                saveFavorites(favorites)
                refresh()
            end,
        })
    end

    function Manga:search(query, page, back)
        local location = "/archive?keyword=" .. util.urlEncode(query)
        if page then location = location .. "&page=" .. page end
        online("Cerco su " .. source.name .. "…", function()
            local html = get(site .. location, 4 * 1024 * 1024)
            local items, seen = {}, {}
            local function results() showList("Risultati · " .. query, items, back) end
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
                            action = function(menu) UI:close(menu); self:browse(target, title, results) end,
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
                        action = function(menu) UI:close(menu); self:search(query, next_page, results) end,
                    }
                    break
                end
            end
            return results
        end)
    end

    local function chapterImages(html)
        local images, seen = {}, {}
        for tag in html:gmatch("<img%s[^>]*>") do
            local classes = " " .. (attribute(tag, "class") or "") .. " "
            if classes:find("%sreader%-page%s") then
                local url = attribute(tag, "data-src") or attribute(tag, "src")
                if url then url = util.htmlEntitiesToUtf8(url) end
                url = mediaUrl(url, "/chapters/")
                if url and not seen[url] then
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

    local function seriesCover(series, cached_only)
        local id = series and series:match("^/manga/(%d+)/")
        if not id then return end
        local prefix = library .. "/cover-" .. id
        local image
        for _, ext in ipairs({ "jpg", "png", "webp" }) do
            if lfs.attributes(prefix .. "." .. ext, "mode") == "file" then
                image = prefix .. "." .. ext
                break
            end
        end
        if cached_only then return image end
        if not image then
            offlineFolder()
            local html = get(site .. series, 4 * 1024 * 1024)
            local url
            for tag in html:gmatch("<meta%s[^>]*>") do
                if attribute(tag, "property") == "og:image" then
                    url = attribute(tag, "content")
                    break
                end
            end
            url = mediaUrl(url and util.htmlEntitiesToUtf8(url), "/mangas/")
            if not url then
                error("Copertina della serie non trovata su questa fonte.", 0)
            end
            local data = get(url, 8 * 1024 * 1024, site .. series)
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
        return image
    end

    local function applyCover(file, series, reader)
        if DocSettings:findCustomCoverFile(file) then return end
        local image = assert(seriesCover(series), "Serie non valida.")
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

    local function chapterIdentity(path)
        return path:match("^/manga/%d+/([%w%-]+)/read/([%w%-]+)$")
    end

    function Manga:managedChapter(file)
        if not file then return end
        local prefix = library .. "/"
        if file:sub(1, #prefix) ~= prefix then
            local root = ffiUtil.realpath(library)
            if not root then return end
            prefix = root .. "/"
            file = ffiUtil.realpath(file) or file
            if file:sub(1, #prefix) ~= prefix then return end
        end
        local name = file:sub(#prefix + 1)
        local slug, id = name:match("^([%w%-]+) %- Capitolo [%d.%-]+ %[([%w%-]+)%]%.cbz$")
        if slug then return slug, id end
        return name:match("^([%w%-]+)%-([%w]+)%.cbz$")
    end

    local function chapterFile(path, label)
        local slug, id = chapterIdentity(path)
        if not slug then return end
        local old_file = library .. "/" .. slug .. "-" .. id .. ".cbz"
        if lfs.attributes(old_file, "mode") == "file" then return old_file end

        local prefix = slug .. " - Capitolo "
        local suffix = " [" .. id .. "].cbz"
        if lfs.attributes(library, "mode") == "directory" then
            for name in lfs.dir(library) do
                if name:sub(1, #prefix) == prefix and name:sub(-#suffix) == suffix
                    and lfs.attributes(library .. "/" .. name, "mode") == "file" then
                    return library .. "/" .. name
                end
            end
        end

        local number = label and label:match("[Cc]apitolo%s+([%-]?%d+[%.%,%d]*)")
        if number then
            number = number:gsub(",", "."):gsub("%.+$", "")
            return library .. "/" .. prefix .. number .. suffix
        end
        return old_file
    end

    local function rememberChapter(path, file, label, title, previous, navigation)
        local series = path:match("^(.-)/read/")
        local current = { file = file, series = series, chapter = path, label = label,
            title = title or seriesTitle(series), previous = previous, navigation = navigation }
        G_reader_settings:saveSetting(last_key, current)
        local slug = series:match("[^/]+$")
        rememberHome(source, slug, file, current.title, label, path)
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
    end

    local function chapterNavigation(html, path)
        local series = path:match("^(.-)/read/")
        local prefix = series .. "/read/"
        local next_path, next_label, previous_path
        for tag in html:gmatch("<a%s[^>]*>") do
            local label = attribute(tag, "aria-label") or ""
            local target = mangaPath(attribute(tag, "href") or "")
            if target and target ~= path and target:sub(1, #prefix) == prefix then
                local label_text = label:match("^Capitolo successivo:%s*(.+)")
                if label_text then
                    next_path, next_label = target, clean(label_text)
                elseif label:match("^Capitolo precedente:") then
                    previous_path = target
                end
            end
        end
        return next_path, next_label, previous_path
    end

    local function downloadChapter(path, label)
        local chapter = site .. path .. "?style=list"
        local html = get(chapter, 4 * 1024 * 1024)
        local heading = html:match("<h1[^>]*>(.-)</h1%s*>")
        local images = chapterImages(html)
        local chapter_label = heading and clean(heading)
        if not chapter_label or not chapter_label:match("[Cc]apitolo%s+%-?%d") then chapter_label = label end
        local file = chapterFile(path, chapter_label)
        local next_path, next_label, previous_path = chapterNavigation(html, path)
        local navigation = next_path and { next_path, next_label, previous_path } or nil
        if lfs.attributes(file, "mode") == "file" then return file, navigation end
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
        local cover_ok, cover_error = pcall(applyCover, file, path:match("^(.-)/read/"))
        if not cover_ok then logger.warn("mangaonline: copertina", cover_error) end
        return file, navigation
    end

    function Manga:readChapter(path, menu, label, title, resume)
        local file = chapterFile(path)
        local navigation
        local function finish()
            local current = resume and G_reader_settings:readSetting(last_key)
            local previous = current and current.chapter == path and current.previous or nil
            if current and current.chapter == path and not navigation then navigation = current.navigation end
            rememberChapter(path, file, label, title, previous, navigation)
            if menu then UI:close(menu) end
            openBook(file)
        end
        if lfs.attributes(file, "mode") == "file" then finish(); return end
        online("Scarico il capitolo…", function()
            file, navigation = downloadChapter(path, label)
            return finish
        end)
    end

    local function hasChapterFile(file, expected)
        if file == expected then return true end
        local actual_path = ffiUtil.realpath(file)
        return actual_path and actual_path == ffiUtil.realpath(expected)
    end

    local function seriesChapters(series)
        local prefix = series .. "/read/"
        local html = get(site .. series, 4 * 1024 * 1024)
        local chapters, seen = {}, {}
        local first, last
        for attrs, body in html:gmatch("<a%s([^>]+)>(.-)</a%s*>") do
            local target = mangaPath(attribute(" " .. attrs, "href") or "")
            if target and target:sub(1, #prefix) == prefix then
                local label = clean(body)
                local classes = " " .. (attribute(" " .. attrs, "class") or "") .. " "
                if label == "Primo capitolo" then first = target end
                if label == "Ultimo capitolo" then last = target end
                if (classes:find("%sch%s") or label:match("^[Vv]ol") or label:match("^[Cc]apitolo%s+%d"))
                    and not seen[target] then
                    chapters[#chapters + 1] = { path = target, label = label }
                    seen[target] = true
                end
            end
        end
        return chapters, first, last
    end

    local function firstChapter(series)
        local chapters, first, last = seriesChapters(series)
        local earliest, lowest
        for _, chapter in ipairs(chapters) do
            if chapter.path == first then return chapter end
            local number = chapter.label:match("[Cc]apitolo%s+([%-]?%d+[.,]?%d*)")
            number = number and tonumber((number:gsub(",", ".")))
            if number and (not lowest or number < lowest) then
                earliest, lowest = chapter, number
            end
        end
        if first then return { path = first, label = "Primo capitolo" } end
        if #chapters == 0 then error("Nessun capitolo disponibile per questa serie.", 0) end
        if chapters[1].path == last then return chapters[#chapters] end
        if chapters[#chapters].path == last then return chapters[1] end
        return earliest or chapters[#chapters]
    end

    local function seriesNavigation(path)
        local chapters, first, last = seriesChapters(path:match("^(.-)/read/"))
        if #chapters == 0 then return end
        local left, right = chapters[1].path, chapters[#chapters].path
        local direction
        if left == last or right == first then
            direction = -1
        elseif left == first or right == last then
            direction = 1
        end
        if not direction then return end
        for index, chapter in ipairs(chapters) do
            if chapter.path == path then
                local following = chapters[index + direction]
                local prior = chapters[index - direction]
                return following and following.path, following and following.label, prior and prior.path
            end
        end
    end

    local completed_key = "mangaonline_completed" .. suffix

    local function setCompleted(slug, id, read)
        local finished = G_reader_settings:readSetting(completed_key) or {}
        finished[slug] = finished[slug] or {}
        if finished[slug][id] == read then return end
        finished[slug][id] = read
        G_reader_settings:saveSetting(completed_key, finished)
        G_reader_settings:flush()
    end

    function Manga:markCompleted(slug, id)
        setCompleted(slug, id, true)
    end

    local function chapterState(file, read)
        if read then return file and "Letto · Offline" or "Letto · Da riscaricare" end
        return file and "Scaricato" or "Da scaricare"
    end

    local function selectChapters(entries, parent)
        local rows = {}
        local download = {}
        local select_all = {}
        local count = 0
        local function refresh(menu)
            count = 0
            local available = 0
            for _, row in ipairs(rows) do
                if row.file then
                    row.text = row.chapter.label .. " · Scaricato"
                else
                    available = available + 1
                    if row.selected then count = count + 1 end
                    row.text = checkbox(row.chapter.label, row.selected)
                end
            end
            download.text = "Scarica (" .. count .. ")"
            select_all.text = count > 0 and count == available and "Deseleziona tutti" or "Seleziona tutti"
            if menu then menu:updateItems() end
            return available
        end
        for _, entry in ipairs(entries) do
            local row = { chapter = entry.chapter, file = entry.file, update = entry.update }
            row.action = function(menu)
                if row.file then return end
                row.selected = not row.selected
                refresh(menu)
            end
            rows[#rows + 1] = row
        end
        select_all.action = function(menu)
            local select = false
            for _, row in ipairs(rows) do
                if not row.file and not row.selected then select = true end
            end
            for _, row in ipairs(rows) do row.selected = select and not row.file end
            refresh(menu)
        end
        download.action = function(menu)
            if count == 0 then
                UI:show(Info:new{ text = "Seleziona almeno un capitolo." })
                return
            end
            local queue = {}
            for i = #rows, 1, -1 do
                if rows[i].selected then queue[#queue + 1] = rows[i] end
            end
            local index, completed = 1, 0
            local stopped = false
            local function finish()
                parent:updateItems()
                local left = refresh(menu)
                if left == 0 then UI:close(menu) end
                local message = ("Disponibili offline · %d su %d"):format(completed, #queue)
                if stopped then message = "Download interrotto. " .. message end
                if count > 0 then message = message .. "\nI capitoli mancanti restano selezionati." end
                UI:show(Info:new{ text = message })
            end
            local function step()
                if stopped or index > #queue then return finish() end
                local row = queue[index]
                local chapter = row.chapter
                local progress = require("ui/widget/buttondialog"):new{
                    title = ("Scarico %d di %d · %s"):format(index, #queue, chapter.label),
                    dismissable = false,
                    buttons = {{ { text = "Interrompi", callback = function() stopped = true end } }},
                }
                UI:show(progress)
                UI:scheduleIn(0.15, function()
                    if not stopped then
                        local ok, file = pcall(function()
                            local existing = chapterFile(chapter.path)
                            if lfs.attributes(existing, "mode") == "file" then return existing end
                            return downloadChapter(chapter.path, chapter.label)
                        end)
                        if ok then
                            row.file, row.selected = file, false
                            row.update(file)
                            completed = completed + 1
                        else
                            logger.warn("mangaonline: download", chapter.label, file)
                            if not Network:isConnected() then stopped = true end
                        end
                    end
                    UI:close(progress)
                    index = index + 1
                    step()
                end)
            end
            Network:runWhenOnline(step)
        end
        if refresh() == 0 then
            UI:show(Info:new{ text = "Tutti i capitoli sono già disponibili offline." })
            return
        end
        local items = { download, select_all }
        for _, row in ipairs(rows) do items[#items + 1] = row end
        if #rows > 8 then items[#items + 1] = download end
        showList("Seleziona capitoli", items, function() parent:updateItems() end)
    end

    function Manga:showChapters(slug, known_path, title, screen, back, current_id)
        local local_files = {}
        if lfs.attributes(library, "mode") == "directory" then
            for name in lfs.dir(library) do
                local file = library .. "/" .. name
                local series_slug, id = self:managedChapter(file)
                if series_slug == slug and lfs.attributes(file, "mode") == "file" then
                    local_files[id] = file
                end
            end
        end
        local loadSource
        local function display(chapters, offline)
            local items = {}
            local entries = {}
            local current_item
            if not offline and #chapters > 0 then
                items[1] = {
                    text = "Seleziona capitoli",
                    action = function(menu) selectChapters(entries, menu) end,
                }
            end
            if offline and source.enabled then
                items[1] = {
                    text = "Carica tutti i capitoli dalla fonte",
                    action = function(menu)
                        screen = menu
                        loadSource()
                    end,
                }
            end
            local finished = (G_reader_settings:readSetting(completed_key) or {})[slug] or {}
            for _, chapter in ipairs(chapters) do
                local id = chapter.id or chapter.path:match("/read/([^/]+)$")
                local file = local_files[id]
                local read = finished[id]
                if file and read == nil then
                    local settings = DocSettings:open(file)
                    local summary = settings:readSetting("summary") or {}
                    read = summary.status == "complete" or settings:readSetting("percent_finished") == 1
                end
                local item = { text = chapter.label .. " · " .. chapterState(file, read) }
                if id == current_id then current_item = item end
                local entry = { chapter = chapter, file = file }
                entry.update = function(path)
                    file, entry.file, local_files[id] = path, path, path
                    item.text = chapter.label .. " · " .. chapterState(file, read)
                end
                entries[#entries + 1] = entry
                item.action = function(menu)
                    local dialog
                    local function refresh()
                        item.text = chapter.label .. " · " .. chapterState(file, read)
                        menu:updateItems()
                    end
                    local function open()
                        UI:close(dialog)
                        if chapter.path then
                            self:readChapter(chapter.path, menu, chapter.label, title, true)
                        elseif file and lfs.attributes(file, "mode") == "file" then
                            UI:close(menu)
                            openBook(file)
                        else
                            UI:show(Info:new{ text = "Capitolo non disponibile offline." })
                        end
                    end
                    local function toggleRead()
                        UI:close(dialog)
                        read = not read
                        setCompleted(slug, id, read)
                        refresh()
                    end
                    local function deleteFile()
                        UI:close(dialog)
                        if self.ui.document and hasChapterFile(self.ui.document.file, file) then
                            UI:show(Info:new{ text = "Chiudi il capitolo prima di eliminarlo." })
                            return
                        end
                        UI:show(Confirm:new{
                            text = "Eliminare dal dispositivo «" .. title .. " · " .. chapter.label .. "»?",
                            ok_text = "Elimina",
                            ok_callback = function()
                                if read then setCompleted(slug, id, true) end
                                if lfs.attributes(file, "mode") == "file" and not os.remove(file) then
                                    UI:show(Info:new{ text = "Impossibile eliminare il capitolo." })
                                    return
                                end
                                entry.update(nil)
                                if offline then
                                    for index, row in ipairs(menu.item_table) do
                                        if row == item then
                                            table.remove(menu.item_table, index)
                                            break
                                        end
                                    end
                                end
                                refresh()
                            end,
                        })
                    end
                    local buttons = {
                        {{ text = file and "Apri" or "Scarica e apri", callback = open }},
                        {{ text = read and "Segna come non letto" or "Segna come letto", callback = toggleRead }},
                    }
                    if file then
                        buttons[#buttons + 1] = {{ text = "Elimina dal dispositivo", callback = deleteFile }}
                    end
                    buttons[#buttons + 1] = {{ text = "←", callback = function() UI:close(dialog) end }}
                    dialog = require("ui/widget/buttondialog"):new{
                        title = chapter.label, buttons = buttons,
                    }
                    UI:show(dialog)
                end
                items[#items + 1] = item
            end
            if #items == 0 then
                UI:show(Info:new{ text = "Nessun capitolo disponibile." })
                return
            end
            UI:close(screen)
            showList(title .. (offline and " · Offline" or ""), items, back, current_item)
        end
        loadSource = function()
            online("Carico i capitoli…", function()
                local chapters = seriesChapters(known_path or resolveSeries(slug))
                return function() display(chapters) end
            end)
        end
        if source.enabled and Network:isConnected() then
            loadSource()
            return
        end
        local chapters = {}
        for id, file in pairs(local_files) do
            local label = file:match(" %- (Capitolo [%d.%-]+) %[[%w%-]+%]%.cbz$") or "Capitolo " .. id
            chapters[#chapters + 1] = { label = label, id = id, path = known_path and known_path .. "/read/" .. id }
        end
        table.sort(chapters, function(a, b)
            return (tonumber(a.label:match("[%d.]+")) or 0) > (tonumber(b.label:match("[%d.]+")) or 0)
        end)
        display(chapters, true)
    end

    function Manga:advanceChapter(file, slug, id)
        if not source.enabled then
            UI:show(Info:new{ text = "Fonte disattivata." })
            return
        end
        if self.advance_pending then return true end
        local function advance()
            if self.advance_pending or not self.ui.document or self.ui.document.file ~= file then return end
            self.advance_pending = true
            local info = Info:new{ text = "Cerco il capitolo successivo…" }
            UI:show(info)
            UI:forceRePaint()
            UI:nextTick(function()
                local current = G_reader_settings:readSetting(last_key)
                if current and chapterFile(current.chapter) then
                    local known_file = chapterFile(current.chapter)
                    if known_file ~= file then
                        local absolute = ffiUtil.realpath(known_file)
                        if not absolute or absolute ~= ffiUtil.realpath(file) then current = nil end
                    end
                else
                    current = nil
                end
                local ok, next_path, next_label, previous_path, path, next_file, navigation = pcall(function()
                    local path = current and current.chapter or resolveSeries(slug) .. "/read/" .. id
                    local next_path, next_label, previous
                    local cached = current and current.navigation
                    if cached then
                        next_path, next_label, previous = cached[1], cached[2], cached[3]
                    else
                        local html = get(site .. path .. "?style=list", 4 * 1024 * 1024)
                        next_path, next_label, previous = chapterNavigation(html, path)
                        if not next_path then
                            next_path, next_label, previous = seriesNavigation(path)
                        end
                    end
                    local next_file, navigation
                    if next_path then
                        next_file = chapterFile(next_path, next_label)
                        if lfs.attributes(next_file, "mode") ~= "file" then
                            next_file, navigation = downloadChapter(next_path, next_label)
                        end
                    end
                    return next_path, next_label, previous, path, next_file, navigation
                end)
                UI:close(info)
                self.advance_pending = nil
                if not self.ui.document or self.ui.document.file ~= file then return end
                if not ok then
                    UI:show(Info:new{ text = "Impossibile aprire il capitolo successivo.\n" .. tostring(next_path) })
                    return
                end
                if not next_path then
                    UI:show(Info:new{ text = "Nessun capitolo successivo trovato su questa fonte." })
                    return
                end
                local status = self.ui.status
                if status and status.markBook and G_reader_settings:isTrue("end_document_auto_mark") then
                    status:markBook(true)
                end
                self.ui:switchDocument(next_file, nil, function(reader)
                    if reader and (not reader.document or not hasChapterFile(reader.document.file, next_file)) then return end
                    rememberChapter(next_path, next_file, next_label, current and current.title, path, navigation)
                    -- Remove only the chapter through which the reader entered this sequence,
                    -- and only when MangaWorld still identifies it as the immediate predecessor.
                    if autoDeletePrevious() and current and previous_path and current.previous == previous_path then
                        local previous_file = chapterFile(previous_path)
                        if previous_file and previous_file ~= file and previous_file ~= next_file
                            and lfs.attributes(previous_file, "mode") == "file" then
                            local removed, err = os.remove(previous_file)
                            if not removed then logger.warn("mangaonline: rimozione capitolo", err) end
                        end
                    end
                end)
            end)
        end
        if Network:isConnected() then
            advance()
        else
            Network:runWhenOnline(advance)
        end
        return true
    end

    function Manga:browse(path, title, back)
        online("Carico " .. source.name .. "…", function()
            local html = get(site .. path, 4 * 1024 * 1024)
            local items, seen = {}, {}
            local seriesOnly = path == "/"
            local name = title
            if not seriesOnly and not name then
                local heading = html:match("<h1[^>]*>(.-)</h1%s*>")
                name = heading and clean(heading) or seriesTitle(path)
            end
            local function reopen()
                showList(seriesOnly and "Serie su " .. source.name or name, items, back)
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
                                else UI:close(menu); self:browse(target, label, reopen) end
                            end,
                        }
                    end
                end
            end
            if #items == 0 then error("Nessun risultato trovato su questa fonte.", 0) end
            if not seriesOnly and not favoriteList()[path] then
                table.insert(items, 1, {
                    text = "Aggiungi ai preferiti",
                    action = function() self:addFavorite(path, name) end,
                })
            end
            return reopen
        end)
    end

    function Manga:openLink(back)
        prompt("Link della serie o del capitolo", "Apri", function(value)
            local path = mangaPath(value)
            if not path then
                UI:show(Info:new{ text = "Inserisci il link di una serie o di un capitolo di questa fonte." })
            elseif path:find("/read/", 1, true) then
                self:readChapter(path)
            else
                self:browse(path, nil, back)
            end
        end, nil, back)
    end

    function Manga:showOffline(back)
        local items = {}
        if lfs.attributes(library, "mode") == "directory" then
            for name in lfs.dir(library) do
                local path = library .. "/" .. name
                if name:match("%.cbz$") and lfs.attributes(path, "mode") == "file" then
                    items[#items + 1] = { text = name:sub(1, -5):gsub(" %[[%w%-]+%]$", ""), action = function(menu)
                        UI:close(menu)
                        openBook(path)
                    end }
                end
            end
        end
        table.sort(items, function(a, b) return a.text < b.text end)
        if #items == 0 then UI:show(Info:new{ text = "Nessun capitolo scaricato." }); return end
        showList("Capitoli scaricati", items, back)
    end

    function Manga:collectHome(history, stored, cards, favorites_only)
        local latest = {}
        if lfs.attributes(library, "mode") == "directory" then
            for name in lfs.dir(library) do
                local file = library .. "/" .. name
                local slug = self:managedChapter(file)
                if slug and lfs.attributes(file, "mode") == "file" then
                    local stamp = lfs.attributes(file, "modification") or 0
                    local entry = latest[slug]
                    if not entry or stamp > entry.stamp or (stamp == entry.stamp and file > entry.file) then
                        latest[slug] = { file = file, stamp = stamp }
                    end
                end
            end
        end
        local opened = {}
        for _, reading in ipairs(history) do
            local slug = self:managedChapter(reading.file)
            if slug and not opened[slug] and lfs.attributes(reading.file, "mode") == "file" then
                opened[slug] = { file = reading.file, time = reading.time or 0 }
            end
        end
        for slug, reading in pairs(stored) do
            if reading.file and lfs.attributes(reading.file, "mode") == "file"
                and (not opened[slug] or reading.time >= opened[slug].time) then
                opened[slug] = reading
            end
        end
        local entries = opened
        if favorites_only then
            entries = {}
            for path, favorite in pairs(favoriteList()) do
                local slug = path:match("[^/]+$")
                if slug then
                    entries[slug] = {
                        reading = opened[slug] or { time = 0 },
                        favorite = favorite,
                        path = path,
                    }
                end
            end
        end
        for slug, entry in pairs(entries) do
            local reading = favorites_only and entry.reading or entry
            local download = latest[slug]
            local resume = reading.file or (download and download.file)
            local old = stored[slug] or {}
            local label = reading.label
            if not label and resume then
                label = resume:match(" %- (Capitolo [%d.%-]+) %[[%w%-]+%]%.cbz$")
            end
            local volume = label and (
                label:match("([Vv]olume%s*[%d.]+)") or label:match("([Vv]ol%.?%s*[%d.]+)")
            )
            local title = (entry.favorite and entry.favorite.title) or reading.title or old.title or slug:gsub("-", " ")
            cards[#cards + 1] = {
                title = title,
                subtitle = volume or (label and label:match("([Cc]apitolo%s+[%d.%-]+)")) or label,
                file = resume, source = source.name, time = reading.time,
                cover = (download and DocSettings:findCustomCoverFile(download.file))
                    or (favorites_only and seriesCover(entry.path, true)),
                fetch_cover = favorites_only and source.enabled and function()
                    return seriesCover(entry.path)
                end,
                chapters = function(screen, back)
                    local series = entry.path or old.chapter and old.chapter:match("^(.-)/read/")
                    local _, current_id = self:managedChapter(resume)
                    self:showChapters(slug, series, title, screen, back, current_id)
                end,
                start = favorites_only and function(screen)
                    online("Cerco il primo capitolo…", function()
                        local chapter = firstChapter(entry.path)
                        return function()
                            self:readChapter(chapter.path, screen, chapter.label, title)
                        end
                    end)
                end,
                remove = favorites_only and function(refresh)
                    removeFavorite(entry.path, title, refresh)
                end,
            }
        end
    end

    return Manga
end

local function mangaMenuIcon(plugin_path)
    if type(plugin_path) == "string" then
        local icon = ffiUtil.realpath(plugin_path .. "/mangaonline-menu.svg")
        if icon and icon:sub(1, 1) == "/" then
            -- KOReader prepends an icon directory and appends the image extension.
            return ("../"):rep(40) .. icon:sub(2, -5)
        end
    end
    return "appbar.pageview"
end

local function addFileManagerTab(items, actions, icon)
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

    items[tab_id] = { icon = icon, text = "mangaonline" }
    local action_order = {}
    for index, action in ipairs(actions) do
        local id = tab_id .. "_" .. index
        items[id] = action
        action_order[index] = id
    end
    order[tab_id] = action_order
    return true
end

local Plugin = Widget:extend{ name = "mangaonline", is_doc_only = false }
local settings_key = "mangaonline_sources"
local default_origin = "https://www.mangaworld.me"

local defaults = {
    next_id = 1,
    sources = {
        { id = "default", name = "MangaWorld", origin = default_origin,
            media = "https://cdn.mangaworld.me", enabled = true },
    },
}

local function sourceSettings()
    return G_reader_settings:readSetting(settings_key) or defaults
end

local function saveSources(settings)
    G_reader_settings:saveSetting(settings_key, settings)
    G_reader_settings:flush()
end

local function showNotice(message)
    UI:show(Info:new{ text = message })
end

local function httpsOrigin(value)
    local host = value:lower():match("^https://([%w%.%-]+)/?$")
    if host and host:find(".", 1, true) and not host:find("..", 1, true)
        and host:match("^%w") and host:match("%w$") then
        return "https://" .. host
    end
end

local function originKey(origin)
    return (origin:gsub("^https://www%.", "https://"))
end

local function validOrigin(value, sources, except_id)
    local origin = httpsOrigin(value)
    if not origin then
        showNotice("Inserisci un indirizzo HTTPS, senza percorsi. Esempio: https://www.esempio.it")
        return
    end
    for _, source in ipairs(sources) do
        if source.id ~= except_id and originKey(source.origin) == originKey(origin) then
            showNotice("Questa fonte è già presente.")
            return
        end
    end
    return origin
end

function Plugin:addSource()
    local draft = {}
    local function list() self:showSources() end
    local nameStep, catalogStep
    local function mediaStep()
        prompt("Indirizzo HTTPS delle immagini (CDN)", "Aggiungi", function(value)
            draft.media = value
            local media = httpsOrigin(value)
            if not media then
                mediaStep()
                showNotice("Inserisci l’indirizzo HTTPS delle immagini, senza percorsi.")
                return
            end
            local settings = sourceSettings()
            if not validOrigin(draft.origin, settings.sources) then return end
            local id = originKey(draft.origin) == originKey(default_origin) and "default"
            for _, source in ipairs(settings.sources) do
                if source.id == "default" then id = nil end
            end
            if not id then
                id = tostring(settings.next_id)
                settings.next_id = settings.next_id + 1
            end
            table.insert(settings.sources, {
                id = id, name = draft.name, origin = draft.origin, media = media, enabled = true,
            })
            saveSources(settings)
            list()
        end, draft.media or draft.origin, catalogStep)
    end
    catalogStep = function()
        prompt("Indirizzo HTTPS del catalogo compatibile con MangaWorld", "Avanti", function(value)
            draft.origin = value
            local origin = validOrigin(value, sourceSettings().sources)
            if not origin then return end
            draft.origin = origin
            mediaStep()
        end, draft.origin, nameStep)
    end
    nameStep = function()
        prompt("Nome della fonte", "Avanti", function(name)
            draft.name = name
            catalogStep()
        end, draft.name, list)
    end
    nameStep()
end

function Plugin:showSources()
    local settings = sourceSettings()
    local items = {
        { text = "Aggiungi fonte", action = function(menu) UI:close(menu); self:addSource() end },
    }
    for index, source in ipairs(settings.sources) do
        items[#items + 1] = {
            text = source.name,
            mandatory = source.enabled and "☑" or "☐",
            action = function(menu)
                UI:close(menu)
                self:editSource(settings, index)
            end,
        }
    end
    showList("Fonti", items, function() self:showSettings() end)
end

function Plugin:editSource(settings, index)
    local source = settings.sources[index]
    local function edit(menu, key, title, validate)
        prompt(title, "Salva", function(value)
            local normalized = validate and validate(value) or (not validate and value)
            if not normalized then return end
            source[key] = normalized
            saveSources(settings)
            UI:close(menu)
            self:editSource(settings, index)
        end, source[key])
    end
    showList(source.name, {
        { text = "Usa questa fonte", mandatory = source.enabled and "☑" or "☐", action = function(menu)
            source.enabled = not source.enabled
            saveSources(settings)
            UI:close(menu)
            self:editSource(settings, index)
        end },
        { text = "Nome · " .. source.name, action = function(menu)
            edit(menu, "name", "Nome della fonte")
        end },
        { text = "Catalogo · " .. source.origin, action = function(menu)
            edit(menu, "origin", "Indirizzo HTTPS del catalogo", function(value)
                return validOrigin(value, settings.sources, source.id)
            end)
        end },
        { text = "Immagini · " .. source.media, action = function(menu)
            edit(menu, "media", "Indirizzo HTTPS delle immagini", function(value)
                local origin = httpsOrigin(value)
                if not origin then showNotice("Inserisci un indirizzo HTTPS senza percorsi.") end
                return origin
            end)
        end },
        { text = "Elimina fonte", action = function(menu)
            UI:show(Confirm:new{
                text = "Eliminare «" .. source.name .. "» dall’elenco delle fonti? I CBZ restano sul dispositivo.",
                ok_callback = function()
                    table.remove(settings.sources, index)
                    saveSources(settings)
                    UI:close(menu)
                    self:showSources()
                end,
            })
        end },
    }, function() self:showSources() end)
end

function Plugin:chooseSource(title, action, include_disabled)
    local items = {}
    local selected
    local function home() self:showShelf() end
    local function picker() showList(title, items, home) end
    for _, source in ipairs(sourceSettings().sources) do
        if source.enabled or include_disabled then
            local catalog = newCatalog(source, self.ui)
            selected = catalog
            items[#items + 1] = { text = source.name, action = function(menu)
                UI:close(menu)
                action(catalog, picker)
            end }
        end
    end
    if #items == 1 then
        action(selected, home)
    elseif #items > 1 then
        picker()
    else
        showNotice("Apri Impostazioni → Fonti per aggiungere o attivare una fonte.")
    end
end

function Plugin:catalogForFile(file, enabled_only)
    if not file then return end
    for _, source in ipairs(sourceSettings().sources) do
        if source.enabled or not enabled_only then
            local catalog = newCatalog(source, self.ui)
            local slug, id = catalog:managedChapter(file)
            if slug then return catalog, slug, id end
        end
    end
end

function Plugin:init()
    self.ui.menu:registerToMainMenu(self)
    local ui = self.ui
    local file = ui.document and ui.document.file
    if not self:catalogForFile(file) then return end
    local routeEvent = ui.handleEvent
    ui.handleEvent = function(reader, event)
        if event.handler == "onEndOfBook" and reader.document
            and reader.document.file == file then
            local catalog, slug, id = self:catalogForFile(file, true)
            if catalog then
                if not self.reader_catalog or self.reader_catalog.source ~= catalog.source
                    or self.reader_catalog.origin ~= catalog.origin
                    or self.reader_catalog.media ~= catalog.media then
                    self.reader_catalog = catalog
                end
                self.reader_catalog:markCompleted(slug, id)
                self.reader_catalog:advanceChapter(file, slug, id)
                return true
            end
        end
        return routeEvent(reader, event)
    end
end

local function updateTask(message, action, done)
    Network:runWhenOnline(function()
        local progress = Info:new{ text = message }
        UI:show(progress)
        UI:forceRePaint()
        UI:nextTick(function()
            local ok, result = pcall(action)
            UI:close(progress)
            if ok then
                done(result)
            else
                showNotice("Aggiornamento non riuscito.\n" .. tostring(result))
            end
        end)
    end)
end

function Plugin:checkUpdates()
    updateTask("Controllo gli aggiornamenti su GitHub…", function()
        local metadata = assert(loadfile(self.path .. "/_meta.lua"))()
        local updater = assert(loadfile(self.path .. "/mangaonline_updater.lua"))()
        return { updater = updater, installed = metadata.version, release = updater.check(metadata.version) }
    end, function(check)
        local release = check.release
        if not release then
            showNotice("Nessuna versione più recente su GitHub.\nVersione installata  " .. check.installed)
            return
        end
        local viewer
        local function install()
            viewer:onClose()
            updateTask("Scarico e verifico " .. release.tag .. "…", function()
                check.updater.install(self.path, release)
            end, function()
                local Device = require("device")
                if Device.canRestart and Device:canRestart() and UI.restartKOReader then
                    UI:show(Confirm:new{
                        text = "Aggiornamento installato. Riavviare KOReader?",
                        ok_text = "Riavvia",
                        cancel_text = "Più tardi",
                        ok_callback = function() UI:restartKOReader() end,
                    })
                else
                    showNotice("Aggiornamento installato. Chiudi e riapri KOReader per usarlo.")
                end
            end)
        end
        viewer = require("ui/widget/textviewer"):new{
            title = "  Novità di mangaonline " .. release.tag,
            text = "Versione installata  " .. check.installed .. "\n\n" .. release.notes,
            add_default_buttons = false,
            buttons_table = {{
                { text = "←", callback = function() viewer:onClose() end },
                { text = "  Installa", callback = install },
            }},
        }
        UI:show(viewer)
    end)
end

function Plugin:showAbout()
    local load_metadata = loadfile(self.path .. "/_meta.lua")
    if not load_metadata then
        showNotice("Informazioni sulla build non disponibili.")
        return
    end
    local metadata = load_metadata()
    local viewer
    viewer = require("ui/widget/textviewer"):new{
        title = "  Informazioni",
        text = table.concat({
        metadata.fullname,
        "Autore  " .. metadata.author,
        "Versione installata  " .. metadata.version,
        "Ultimo aggiornamento  " .. metadata.updated,
        }, "\n"),
        add_default_buttons = false,
        buttons_table = {{ { text = "←", callback = function() viewer:onClose() end } }},
    }
    UI:show(viewer)
end

-- Font Awesome glyphs from KOReader's Nerd Fonts fallback.
function Plugin:menuItems()
    local menu = {
        { text = "  Home", callback = function() self:showShelf() end },
        { text = "  Serie aggiornate", callback = function()
            self:chooseSource("Serie aggiornate", function(c, back) c:browse("/", nil, back) end)
        end },
        { text = "  Cerca manga", callback = function()
            self:chooseSource("Cerca manga", function(c, back)
                local function search()
                    prompt("Cerca per titolo", "Cerca", function(query) c:search(query, nil, search) end, nil, back)
                end
                search()
            end)
        end },
        { text = "  Preferiti", callback = function()
            self:showShelf(true)
        end },
        { text = "  Apri un link", callback = function()
            self:chooseSource("Apri un link", function(c, back) c:openLink(back) end)
        end },
        { text = "  Capitoli scaricati", callback = function()
            self:chooseSource("Capitoli scaricati", function(c, back) c:showOffline(back) end, true)
        end },
        { text = "  Impostazioni", callback = function() self:showSettings() end },
    }
    local file = self.ui.document and self.ui.document.file
    local catalog, slug = self:catalogForFile(file, true)
    if catalog then
        local current = catalog:currentChapter()
        if current and current.file == file and catalog:canFavorite(current) then
            table.insert(menu, 1, {
                text = "  Aggiungi la serie ai preferiti",
                callback = function() catalog:addFavorite(current.series, current.title) end,
            })
        end
        table.insert(menu, 1, {
            text = "  Capitolo successivo",
            callback = function()
                local active, active_slug, active_id = self:catalogForFile(file, true)
                if active then
                    if not self.reader_catalog or self.reader_catalog.source ~= active.source
                        or self.reader_catalog.origin ~= active.origin
                        or self.reader_catalog.media ~= active.media then
                        self.reader_catalog = active
                    end
                    self.reader_catalog:advanceChapter(file, active_slug, active_id)
                end
            end,
        })
        local series = current and current.file == file and current.series
        table.insert(menu, 1, {
            text = "  Scarica la copertina della serie",
            enabled_func = function() return not DocSettings:findCustomCoverFile(file) end,
            callback = function() catalog:downloadCurrentCover(file, slug, series) end,
        })
    end
    return menu
end

function Plugin:showShelf(favorites_only, start_page, home_page)
    local history = require("readhistory").hist or {}
    local stored = G_reader_settings:readSetting(libraryHistoryKey) or {}
    local cards = {}
    local heading = favorites_only and "Preferiti" or "Home"
    for _, source in ipairs(sourceSettings().sources) do
        newCatalog(source, self.ui):collectHome(history, stored[source.id] or {}, cards, favorites_only)
    end
    table.sort(cards, function(a, b)
        if a.time ~= b.time then return a.time > b.time end
        if a.title ~= b.title then return a.title < b.title end
        return a.source < b.source
    end)

    local Blitbuffer = require("ffi/blitbuffer")
    local ButtonTable = require("ui/widget/buttontable")
    local FocusManager = require("ui/widget/focusmanager")
    local Frame = require("ui/widget/container/framecontainer")
    local Button = require("ui/widget/button")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local Center = require("ui/widget/container/centercontainer")
    local Group = require("ui/widget/horizontalgroup")
    local HGap = require("ui/widget/horizontalspan")
    local VGap = require("ui/widget/verticalspan")
    local Image = require("ui/widget/imagewidget")
    local Text = require("ui/widget/textboxwidget")
    local Font = require("ui/font")
    local Geom = require("ui/geometry")
    local Device = require("device")
    local Screen = Device.screen
    local ShelfScreen = FocusManager:extend{ covers_fullscreen = true, modal = true }
    local width, screen_height = Screen:getWidth(), Screen:getHeight()
    local inset = Screen:scaleBySize(12)
    local border = math.max(1, Screen:scaleBySize(1))
    local padding = Screen:scaleBySize(7)
    local gap = Screen:scaleBySize(5)
    local column = math.floor((width - 3 * inset) / 2)
    local inner = column - 2 * (padding + border)
    local action_width = math.floor((inner - gap) / 2)
    local columns = 2
    local per_page = columns * 2
    local pages = math.max(1, math.ceil(#cards / per_page))
    local function showPage(page)
        local screen
        local function back()
            UI:close(screen)
            if favorites_only then self:showShelf(false, home_page) else self:showHome() end
            return true
        end
        local controls = {{
            { text = "‹ Precedente", enabled = page > 1, callback = function()
                UI:close(screen)
                showPage(page - 1)
            end },
            { text = "←", callback = back },
            { text = "Successiva ›", enabled = page < pages, callback = function()
                UI:close(screen)
                showPage(page + 1)
            end },
        }}
        local footer = ButtonTable:new{ width = width, buttons = controls, zero_sep = true }
        local shortcut
        if not favorites_only then
            shortcut = Button:new{
                text = "  Preferiti", text_font_size = 17, bordersize = 0,
                callback = function()
                    UI:close(screen)
                    self:showShelf(true, 1, page)
                end,
            }
        end
        local title = Text:new{
            text = (favorites_only and "  " or "  ") .. heading .. "   " .. page .. "/" .. pages,
            width = width - 2 * inset - (shortcut and shortcut:getSize().w or 0),
            face = Font:getFace("tfont"), alignment = "left",
        }
        local header = Frame:new{
            bordersize = 0, padding = 0, padding_left = inset, padding_right = inset,
            padding_top = gap, padding_bottom = gap,
            Group:new{ title, shortcut },
        }
        local body_height = screen_height - header:getSize().h - footer:getSize().h
        local card_height = math.floor((body_height - 3 * inset) / 2)
        local rows, focus_rows = {}, {}
        local pending_covers = {}
        local closed = false
        local first = (page - 1) * per_page + 1
        for i = first, math.min(page * per_page, #cards) do
            local row_index = math.floor((i - first) / columns) + 1
            local levels = favorites_only and 3 or 2
            local offset = (row_index - 1) * levels
            if not rows[row_index] then
                rows[row_index] = Group:new{ not_focusable = true }
                for level = 1, levels do focus_rows[offset + level] = {} end
            end
            local row = rows[row_index]
            local card = cards[i]
            local function refresh()
                self:showShelf(favorites_only, page, home_page)
            end
            local function chapterList()
                card.chapters(screen, refresh)
            end
            if #row > 0 then row[#row + 1] = HGap:new{ width = inset } end
            local label = Button:new{
                text = card.title, width = inner, callback = chapterList,
                bordersize = 0, padding_v = 0, text_font_size = 18, text_font_bold = true,
            }
            local subtitle = Button:new{
                text = card.subtitle or (card.file and "In lettura" or "Da iniziare"),
                width = inner, bordersize = 0, padding_v = 0,
                text_font_size = 14, text_font_bold = false, callback = chapterList,
            }
            local resume = Button:new{
                text = card.file and "  Continua" or "  Inizia",
                width = action_width, text_font_size = 16, padding_h = gap, padding_v = gap,
                callback = function()
                    if not card.file then
                        card.start(screen)
                        return
                    end
                    UI:close(screen)
                    if lfs.attributes(card.file, "mode") == "file" then
                        require("apps/reader/readerui"):showReader(card.file)
                    else
                        refresh()
                    end
                end,
            }
            local chapters = Button:new{
                text = "  Capitoli", width = action_width, text_font_size = 16, padding_h = gap, padding_v = gap, callback = chapterList,
            }
            local actions = Group:new{ resume, HGap:new{ width = gap }, chapters }
            local controls_height = label:getSize().h + subtitle:getSize().h + actions:getSize().h + 2 * gap
            table.insert(focus_rows[offset + 1], label)
            table.insert(focus_rows[offset + 2], resume)
            table.insert(focus_rows[offset + 2], chapters)
            local remove
            if favorites_only then
                remove = Button:new{
                    text = "  Rimuovi dai preferiti", width = inner, text_font_size = 15,
                    bordersize = 0, padding_v = gap, text_font_bold = false,
                    callback = function()
                        card.remove(function()
                            UI:close(screen)
                            refresh()
                        end)
                    end,
                }
                controls_height = controls_height + remove:getSize().h
                table.insert(focus_rows[offset + 3], remove)
            end
            local height = math.max(1, card_height - 2 * (padding + border) - controls_height)
            local picture
            if card.cover and lfs.attributes(card.cover, "mode") == "file" then
                picture = Image:new{
                    file = card.cover, width = inner, height = height, scale_factor = 0,
                }
            else
                picture = Text:new{
                    text = "Copertina non disponibile", width = inner,
                    face = Font:getFace("smallinfofont"), alignment = "center",
                }
            end
            local holder = Center:new{ dimen = Geom:new{ w = inner, h = height }, picture }
            if not card.cover and card.fetch_cover then
                pending_covers[#pending_covers + 1] = function()
                    local image = card.fetch_cover()
                    if not image or closed then return end
                    local replacement = Image:new{
                        file = image, width = inner, height = height, scale_factor = 0,
                    }
                    holder[1]:free()
                    holder[1] = replacement
                    card.cover = image
                    UI:setDirty(screen, "ui")
                end
            end
            row[#row + 1] = Frame:new{
                padding = padding, bordersize = border, radius = Screen:scaleBySize(8),
                color = Blitbuffer.COLOR_DARK_GRAY, background = Blitbuffer.COLOR_WHITE,
                VerticalGroup:new{
                    holder,
                    VGap:new{ width = gap },
                    label,
                    subtitle,
                    VGap:new{ width = gap },
                    actions,
                    remove,
                },
            }
        end
        local body
        if #rows == 0 then
            body = Text:new{
                text = favorites_only and "Non hai ancora aggiunto serie ai preferiti"
                    or "Apri una serie per ritrovarla qui",
                width = width - 2 * inset, face = Font:getFace("smallinfofont"), alignment = "center",
            }
        else
            if #rows == 2 then table.insert(rows, 2, VGap:new{ width = inset }) end
            body = VerticalGroup:new(rows)
        end
        local layout = VerticalGroup:new{
            header,
            Center:new{ dimen = Geom:new{ w = width, h = body_height }, body },
            footer,
        }
        if shortcut then table.insert(focus_rows, 1, { shortcut }) end
        screen = ShelfScreen:new{
            layout = focus_rows,
            onClose = back,
            onShow = function(widget) UI:setDirty(widget, "ui") end,
            onCloseWidget = function()
                closed = true
                UI:setDirty(nil, "ui")
            end,
            Frame:new{ padding = 0, bordersize = 0, background = Blitbuffer.COLOR_WHITE, layout },
        }
        if Device:hasKeys() then
            screen.key_events.Close = { { Device.input.group.Back } }
        end
        screen:mergeLayoutInVertical(footer)
        screen:refocusWidget()
        UI:show(screen)
        local function loadNextCover()
            if closed or not Network:isConnected() then return end
            local load = table.remove(pending_covers, 1)
            local ok, err = pcall(load)
            if not ok then logger.warn("mangaonline: copertina preferiti", err) end
            if #pending_covers > 0 then UI:scheduleIn(0.1, loadNextCover) end
        end
        if #pending_covers > 0 then UI:scheduleIn(0.1, loadNextCover) end
    end
    showPage(math.min(start_page or 1, pages))
end

function Plugin:showHome()
    local items = {}
    for _, item in ipairs(self:menuItems()) do
        if not item.enabled_func or item.enabled_func() then
            items[#items + 1] = { text = item.text, action = function(menu)
                UI:close(menu)
                item.callback()
            end }
        end
    end
    showList("mangaonline", items)
end

function Plugin:showSettings()
    showList("Impostazioni", {
        { text = "  Fonti", action = function(menu) UI:close(menu); self:showSources() end },
        {
            text = "  Eliminazione automatica",
            mandatory = autoDeletePrevious() and "☑" or "☐",
            action = function(menu)
                G_reader_settings:saveSetting(autoDeletePreviousKey, not autoDeletePrevious())
                G_reader_settings:flush()
                UI:close(menu)
                self:showSettings()
            end,
        },
        { text = "  Informazioni", action = function() self:showAbout() end },
        { text = "  Aggiornamenti", action = function(menu) UI:close(menu); self:showUpdates() end },
    }, function() self:showShelf() end)
end

function Plugin:showUpdates()
    showList("Aggiornamenti", {
        { text = "  Controlla su GitHub", action = function() self:checkUpdates() end },
    }, function() self:showSettings() end)
end

function Plugin:addToMainMenu(items)
    local menu = self:menuItems()
    if not self.ui.document and addFileManagerTab(items, menu, mangaMenuIcon(self.path)) then return end
    items.mangaonline = {
        text = "mangaonline", sorting_hint = "more_tools", sub_item_table = menu,
    }
end

return Plugin
