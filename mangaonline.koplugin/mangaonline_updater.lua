-- SPDX-License-Identifier: AGPL-3.0-only
local Updater = {}
local Archive = require("ffi/archiver")
local http = require("socket.http")
local https = require("ssl.https")
local lfs = require("libs/libkoreader-lfs")
local socketutil = require("socketutil")
local sha2 = require("ffi/sha2")
local json = require("rapidjson")
local repo = "massimomichelotti90-byte/mangaonline"
local latest = "https://api.github.com/repos/" .. repo .. "/releases/latest"
local max_zip = 4 * 1024 * 1024

local function verifiedSocket(host)
    local cafile
    for _, path in ipairs({ "data/ca-bundle.crt", "/etc/ssl/certs/ca-certificates.crt",
        "/etc/ssl/cert.pem" }) do
        if lfs.attributes(path, "mode") == "file" then cafile = path; break end
    end
    assert(cafile and https.tcp, "Verifica HTTPS non disponibile su questa installazione.")
    local create = https.tcp{ verify = "peer", cafile = cafile }
    return function()
        local conn = create()
        local connect = conn.connect
        function conn:connect(actual_host, port)
            assert(actual_host == host and tonumber(port) == 443, "Destinazione HTTPS non valida.")
            local ok, err = connect(self, actual_host, port)
            if not ok then return ok, err end
            local cert = self.sock:getpeercertificate()
            local alt = cert and cert:extensions()["2.5.29.17"]
            for _, dns in ipairs(alt and alt.dNSName or {}) do
                dns = dns:lower()
                if dns == host or (host:match("^[^.]+(%..+)$")
                    and dns == "*" .. host:match("^[^.]+(%..+)$")) then return ok end
            end
            self.sock:close()
            return nil, "Il certificato HTTPS non corrisponde al server GitHub."
        end
        return conn
    end
end

local trusted = { ["api.github.com"] = true, ["github.com"] = true,
    ["release-assets.githubusercontent.com"] = true, ["objects.githubusercontent.com"] = true }

local function get(url, max_size)
    for _ = 1, 4 do
        local host = url:match("^https://([%w%.%-]+)/")
        assert(host and trusted[host], "Indirizzo GitHub non autorizzato.")
        local chunks, total = {}, 0
        local create = verifiedSocket(host)
        socketutil:set_timeout(20, 45)
        local ok, result, code, headers = pcall(http.request, {
            url = url, port = 443, redirect = false, create = create,
            headers = { ["User-Agent"] = "mangaonline-KOReader", Accept = "*/*",
                ["Accept-Encoding"] = "identity" },
            sink = function(chunk, err)
                if err then return nil, err end
                if chunk then
                    total = total + #chunk
                    if total > max_size then return nil, "Risposta troppo grande." end
                    chunks[#chunks + 1] = chunk
                end
                return 1
            end,
        })
        socketutil:reset_timeout()
        assert(ok and result, "Connessione a GitHub non riuscita (" .. tostring(code or result) .. ").")
        code = tonumber(code)
        if code == 200 then return table.concat(chunks) end
        assert((code == 301 or code == 302 or code == 303 or code == 307 or code == 308)
            and headers and headers.location, "GitHub ha risposto con HTTP " .. tostring(code) .. ".")
        url = headers.location
    end
    error("Troppi reindirizzamenti da GitHub.")
end

local function version(value)
    if type(value) ~= "string" then return end
    local a, b, c = value:match("^v?(%d+)%.(%d+)%.(%d+)$")
    if a then return { tonumber(a), tonumber(b), tonumber(c) } end
end

local function releaseNotes(body)
    if type(body) ~= "string" or not body:find("%S") then
        return "Per questa versione non sono state pubblicate note di aggiornamento."
    end
    local lines = {}
    for line in (body:gsub("\r\n?", "\n") .. "\n"):gmatch("(.-)\n") do
        line = line:gsub("^#+%s+", ""):gsub("^%s*[%-%*%+]%s+", "• ")
        line = line:gsub("%*%*(.-)%*%*", "%1"):gsub("`([^`]+)`", "%1")
        lines[#lines + 1] = line
    end
    return table.concat(lines, "\n")
end

function Updater.check(installed)
    local current = assert(version(installed), "Versione installata non riconosciuta.")
    local release = json.decode(get(latest, 512 * 1024))
    assert(type(release) == "table" and not release.draft and not release.prerelease,
        "Release stabile GitHub non disponibile.")
    local tag = release.tag_name
    local remote = assert(version(tag), "Versione GitHub non riconosciuta.")
    local newer = false
    for i = 1, 3 do
        if remote[i] ~= current[i] then newer = remote[i] > current[i]; break end
    end
    if not newer then return end
    local filename = "mangaonline-" .. tag .. ".koplugin.zip"
    local url = "https://github.com/" .. repo .. "/releases/download/" .. tag .. "/" .. filename
    for _, asset in ipairs(release.assets or {}) do
        if asset.name == filename and asset.browser_download_url == url then
            local digest = type(asset.digest) == "string" and asset.digest:match("^sha256:(%x+)$")
            assert(digest and #digest == 64 and type(asset.size) == "number"
                and asset.size > 0 and asset.size <= max_zip, "Il pacchetto della release non è verificabile.")
            return { tag = tag, url = url, digest = digest:lower(), size = asset.size,
                notes = releaseNotes(release.body) }
        end
    end
    error("ZIP installabile non trovato nella release " .. tag .. ".")
end

local function write(file, data)
    local out = assert(io.open(file, "wb"))
    local ok, err = out:write(data)
    local closed, close_err = out:close()
    assert(ok and closed, err or close_err)
end

function Updater.install(path, release)
    assert(type(path) == "string" and path:match("/mangaonline%.koplugin$")
        and lfs.symlinkattributes(path, "mode") == "directory", "Cartella del plugin non riconosciuta.")
    local zip = get(release.url, max_zip)
    assert(#zip == release.size and sha2.sha256(zip) == release.digest
        and zip:sub(1, 4) == "PK\3\4", "Lo ZIP non corrisponde alla release GitHub.")
    local stamp = ".mangaonline-" .. tostring(os.time())
    local stage = path .. stamp .. "-stage"
    local backup = path .. stamp .. "-backup"
    assert(not lfs.symlinkattributes(backup), "Esiste già una copia di sicurezza per questo aggiornamento.")
    assert(lfs.mkdir(stage), "Impossibile preparare la cartella di aggiornamento.")
    local archive_path = stage .. "/.download.zip"
    local reader = Archive.Reader:new()
    local extracted = {}
    local ok, err = pcall(function()
        write(archive_path, zip)
        assert(reader:open(archive_path), "ZIP non leggibile.")
        local total, count = 0, 0
        for entry in reader:iterate() do
            count = count + 1
            assert(count <= 32, "Troppi file nel pacchetto.")
            if entry.path ~= "LICENSE" and entry.path ~= "mangaonline.koplugin/" then
                local name = entry.path:match("^mangaonline%.koplugin/([%w][%w%._%-]*)$")
                    or entry.path:match("^mangaonline%.koplugin/(_meta%.lua)$")
                assert(name and not extracted[name] and entry.mode == "file"
                    and entry.size > 0 and entry.size <= 1024 * 1024, "File inatteso nello ZIP.")
                total = total + entry.size
                assert(total <= max_zip, "Contenuto ZIP troppo grande.")
                local data = reader:extractToMemory(entry.path)
                assert(type(data) == "string" and #data == entry.size, "File incompleto nello ZIP.")
                if name:match("%.lua$") then
                    assert(data:byte(1) ~= 27 and loadstring(data, name), "File Lua non valido.")
                end
                if name == "_meta.lua" then
                    local metadata_version = data:match('version%s*=%s*"(%d+%.%d+%.%d+)"')
                    assert(metadata_version and "v" .. metadata_version == release.tag, "Metadati della versione non corrispondenti.")
                end
                extracted[name] = true
                write(stage .. "/" .. name, data)
            end
        end
        assert(not reader.err and extracted["main.lua"] and extracted["_meta.lua"]
            and extracted["mangaonline_updater.lua"], "Pacchetto plugin incompleto.")
        reader:close()
        assert(os.remove(archive_path))
        assert(os.rename(path, backup))
        local installed, install_error = os.rename(stage, path)
        if not installed then
            local restored = os.rename(backup, path)
            assert(restored, "Ripristino non riuscito. Copia precedente: " .. backup)
            error(install_error)
        end
    end)
    if not ok then
        reader:close()
        os.remove(archive_path)
        for name in pairs(extracted) do os.remove(stage .. "/" .. name) end
        lfs.rmdir(stage)
        error(err, 0)
    end
end

return Updater
