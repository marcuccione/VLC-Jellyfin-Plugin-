-- VLC Metadata Scraper + Jellyfin File Renamer (TV shows and movies)
-- VLC 3.x Lua extension. Requires curl and a TMDB API key or Read Access Token.
--
-- Renames the file in the folder it is already in. Nothing is moved.
--   TV:     <Show> - S01E02 - <Title>.mkv
--   Movie:  <Title> (Year).mkv

-- The key is saved after its first successful use. You can also preset it here.
local TMDB_TOKEN = ""

function descriptor()
    return {
        title = "Show Metadata + Jellyfin Renamer",
        version = "4.0",
        --author = "ChatGPT",
        shortdesc = "Fetch metadata and rename TV episodes or movies for Jellyfin",
        description = "Fetch TMDB metadata and rename the current file for Jellyfin.",
        capabilities = { "input-listener" }
    }
end

-- VLC scans extensions with no Lua standard libraries loaded, so nothing at
-- file level may call one. The platform is detected in activate().
local is_windows = false
local VIDEO_EXT = {
    mkv = true, mp4 = true, m4v = true, avi = true, mov = true, wmv = true,
    ts = true, m2ts = true, mpg = true, mpeg = true, webm = true, flv = true, ogm = true
}
local TV, MOVIE = 1, 2  -- dropdown ids

local dlg, ui
local json
local state = {}
local settings = {}     -- saved between sessions: token, used_link, mode
local seen_link         -- last TMDB link taken from the clipboard
local mode = TV         -- which set of fields is on screen

---------------------------------------------------------------- text and paths

local function trim(s)
    return ((s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function escape_html(s)
    return (tostring(s):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

local function status(msg)
    ui.status:set_text((escape_html(msg):gsub("\n", "<br>")))
    dlg:update()
end

local function sanitize(s)
    s = (s or ""):gsub(":%s+", " - "):gsub('[<>:"/\\|?*]', ""):gsub("%c", "")
    s = trim((s:gsub("%s+", " ")))
    s = s:gsub("[%. ]+$", "")          -- Windows drops trailing dots/spaces
    s = s:gsub("^%.+", "")             -- no hidden files, "." or ".."
    local stem = (s:match("^[^%.]*") or ""):upper()
    if stem == "CON" or stem == "PRN" or stem == "AUX" or stem == "NUL"
        or stem:match("^COM%d$") or stem:match("^LPT%d$") then
        s = "_" .. s
    end
    return s
end

-- Cut to at most n bytes without splitting a UTF-8 character.
local function utf8_cut(s, n)
    if #s <= n then return s end
    while n > 0 do
        local b = s:byte(n + 1)
        if b < 128 or b >= 192 then break end
        n = n - 1
    end
    return trim(s:sub(1, n))
end

local function basename(path)
    return path:match(is_windows and "[^/\\]*$" or "[^/]*$")
end

local function dirname(path)
    return path:match(is_windows and "^(.*)[/\\]" or "^(.*)/") or "."
end

local function join(dir, name)
    return (dir:gsub(is_windows and "[/\\]+$" or "/+$", "")) .. (is_windows and "\\" or "/") .. name
end

local function uri_to_path(uri)
    if not uri or not uri:match("^file://") then return nil end
    local p = uri:sub(8):gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end)
    p = p:gsub("^localhost/", "/")
    if is_windows then
        if p:sub(1, 1) ~= "/" then p = "//" .. p end   -- network share
        p = p:gsub("^/([A-Za-z]:)", "%1"):gsub("/", "\\")
    end
    return p
end

local function file_exists(path)
    local f = vlc.io.open(path, "rb")   -- unlike io.open, handles UTF-8
    if f then f:close() return true end
    return false
end

---------------------------------------------------------------- saved settings

local function settings_path()
    return join(vlc.config.userdatadir(), "jellyfin_renamer.conf")
end

-- Plain text: token, last link used for a rename, last mode (one per line).
local function load_settings()
    settings = {}
    local f = vlc.io.open(settings_path(), "rb")
    if not f then return end
    local text = f:read("*a") or ""
    f:close()
    local token, link, saved_mode =
        text:match("^([^\r\n]*)\r?\n?([^\r\n]*)\r?\n?([^\r\n]*)")
    if token ~= "" then settings.token = token end
    if link ~= "" then settings.used_link = link end
    settings.mode = tonumber(saved_mode) == MOVIE and MOVIE or TV
end

local function save_settings()
    local path = settings_path()
    local f = vlc.io.open(path, "wb")
    if not f then return false end
    f:write((settings.token or "") .. "\n" .. (settings.used_link or "") .. "\n"
        .. tostring(settings.mode or TV) .. "\n")
    f:close()
    if not is_windows then     -- readable by this user only
        os.execute("chmod 600 '" .. path:gsub("'", "'\\''") .. "'")
    end
    return true
end

local function forget_key()
    settings.token = nil
    ui.token:set_text("")
    status(save_settings() and "Saved key removed." or "Could not update the settings file.")
end

---------------------------------------------------------------- clipboard

-- Returns a TMDB TV or movie link if one is on the clipboard, otherwise nil.
local function clipboard_link()
    local command = "pbpaste 2>/dev/null || wl-paste -n 2>/dev/null"
        .. " || xclip -selection clipboard -o 2>/dev/null || xsel -b -o 2>/dev/null"
    if is_windows then
        command = 'powershell -NoProfile -NonInteractive -Command "Get-Clipboard"'
    end
    local pipe = io.popen(command)
    if not pipe then return nil end
    local text = pipe:read("*a") or ""
    pipe:close()
    local tail = "/[%w%-%._~/%%?=&]+"
    return text:match("https?://[%w%.]*themoviedb%.org/tv" .. tail)
        or text:match("https?://[%w%.]*themoviedb%.org/movie" .. tail)
end

-- Returns TV or MOVIE, the TMDB id, and any season and episode in the link.
local function parse_link(link)
    local id = link:match("themoviedb%.org/movie/(%d+)")
    if id then return MOVIE, tonumber(id) end
    id = link:match("themoviedb%.org/tv/(%d+)")
    if not id then return nil end
    return TV, tonumber(id), tonumber(link:match("/season/(%d+)")),
        tonumber(link:match("/episode/(%d+)"))
end

---------------------------------------------------------------- current file

local function current_item()
    return vlc.input.item()
end

local function current_path()
    local item = current_item()
    return item and uri_to_path(item:uri())
end

-- Returns season, episode, text before the marker, is_multi_episode
local function parse_episode(name)
    local patterns = {
        "()%f[%w][Ss](%d%d?)[ %._%-]?[Ee](%d%d?%d?)()",
        "()%f[%w](%d%d?)[Xx](%d%d)%f[%W]()"
    }
    for _, pattern in ipairs(patterns) do
        local from, s, e, after = name:match(pattern)
        if from then
            local rest = name:sub(after)
            local multi = rest:match("^[ %._]?%-?[Ee]%d") or rest:match("^%-%d%d%f[%W]")
                or rest:match("^[Xx]%d%d")
            return tonumber(s), tonumber(e), name:sub(1, from - 1), multi ~= nil
        end
    end
end

-- "The.Office.(2005)." -> "The Office", "2005"
local function clean_show(s)
    s = (s or ""):gsub("^%s*%b[]", ""):gsub("%[tmdbid%-%d+%]", "")
    s = trim((s:gsub("[%._]+", " "):gsub("%s+", " ")))
    s = s:gsub("[%s%-%(%[]+$", "")
    local name, year = s:match("^(.-)%s*%(?([12][90]%d%d)%)?$")
    if name and name ~= "" then
        s = name:gsub("[%s%-%(]+$", "")
    else
        year = nil
    end
    return sanitize(s), year
end

-- "Blade.Runner.2049.2017.1080p" -> "Blade Runner 2049", "2017"
local function parse_movie(stem)
    stem = stem:gsub("_t%d%d%d?$", "")   -- MakeMKV title suffix
    local latest = tonumber(os.date("%Y")) + 1
    local cut, year
    for from, y in stem:gmatch("()%f[%w]([12][90]%d%d)%f[%W]") do
        local n = tonumber(y)
        if from > 1 and n >= 1880 and n <= latest then cut, year = from, y end
    end
    if cut then
        stem = stem:sub(1, cut - 1)
    else                                 -- no year: cut at a quality tag
        local lower = stem:lower()
        for _, tag in ipairs({ "2160p", "1080p", "720p", "480p", "bluray", "bdrip",
                               "brrip", "webrip", "web%-dl", "dvdrip", "hdtv" }) do
            local from = lower:find(tag, 1)
            if from and from > 1 and from <= #stem then stem, lower = stem:sub(1, from - 1), lower:sub(1, from - 1) end
        end
    end
    local title = clean_show(stem)
    return title, year
end

local function is_season_folder(name)
    name = name:lower()
    return name == "specials" or name:match("^season[ %._%-]*%d+$") ~= nil
end

---------------------------------------------------------------- TMDB

local function url_encode(s)
    return (s:gsub("[^%w%-_%.~]", function(c)
        return string.format("%%%02X", c:byte())
    end))
end

local function tmdb_request(endpoint, query)
    local token = trim(ui.token:get_text())
    if token == "" then return nil, "Enter a TMDB API key or Read Access Token." end
    if not token:match("^[%w%._%-]+$") then return nil, "The TMDB key contains invalid characters." end
    if not json then
        local ok, mod = pcall(require, "dkjson")
        if not ok then return nil, "VLC's dkjson module could not be loaded." end
        json = mod
    end

    local url = "https://api.themoviedb.org/3/" .. endpoint
    local params, auth = query or "", ""
    if #token == 32 then                 -- v3 API key
        params = params .. (params ~= "" and "&" or "") .. "api_key=" .. token
    else                                 -- v4 Read Access Token
        auth = ' -H "Authorization: Bearer ' .. token .. '"'
    end
    if params ~= "" then url = url .. "?" .. params end

    -- url and token contain only safe characters, so double quotes suffice
    vlc.keep_alive()   -- stops VLC reporting a hung extension
    local pipe = io.popen('curl -sL --max-time 15' .. auth .. ' "' .. url .. '"')
    if not pipe then return nil, "Could not start curl." end
    local raw = pipe:read("*a")
    pipe:close()
    if not raw or raw == "" then return nil, "No response. Check curl and your connection." end

    local ok, data = pcall(json.decode, raw)
    if not ok or type(data) ~= "table" then return nil, "TMDB sent an unreadable response." end
    if data.success == false then
        return nil, "TMDB: " .. tostring(data.status_message or "request failed")
    end
    if token ~= settings.token then
        settings.token = token
        save_settings()
    end
    return data
end

local function year_of(date)
    return type(date) == "string" and date:match("^%d%d%d%d") or nil
end

---------------------------------------------------------------- planning

local function number_field(widget, max)
    local text = trim(widget:get_text())
    if not text:match("^%d+$") then return nil end
    local n = tonumber(text)
    if n > max then return nil end
    return n
end

local function lookup_key()
    return table.concat({ sanitize(ui.show_name:get_text()),
        tostring(number_field(ui.season, 9999)),
        tostring(number_field(ui.episode, 9999)) }, "|")
end

local function tv_base()
    local show_name = sanitize(ui.show_name:get_text())
    local season = number_field(ui.season, 9999)
    local episode = number_field(ui.episode, 9999)
    local episode_title = sanitize(ui.episode_title:get_text())
    if show_name == "" then return nil, "Enter a show name." end
    if not season then return nil, "Season must be a whole number (0 = specials)." end
    if not episode or episode < 1 then return nil, "Episode must be 1 or higher." end
    if state.multi then return nil, "Multi-episode file: please rename this one by hand." end
    if state.fetched_key and episode_title == state.fetched_title and lookup_key() ~= state.fetched_key then
        return nil, "Show, season or episode changed. Look up again, or clear the episode title."
    end
    local base = utf8_cut(show_name, 100) .. string.format(" - S%02dE%02d", season, episode)
    if episode_title ~= "" then
        base = base .. " - " .. utf8_cut(episode_title, 230 - #base)
        base = base:gsub("[%. ]+$", "")
    end
    return base
end

local function movie_base()
    local title = sanitize(ui.show_name:get_text())
    local year = trim(ui.year:get_text())
    if title == "" then return nil, "Enter a movie title." end
    if not year:match("^[12][890]%d%d$") then return nil, "Enter the 4-digit release year." end
    return utf8_cut(title, 200) .. " (" .. year .. ")"
end

-- Validate every field and work out source and destination.
local function build_plan()
    if not state.path then return nil, "Read a local video file first." end
    local base, err
    if mode == MOVIE then base, err = movie_base() else base, err = tv_base() end
    if not base then return nil, err end

    local ext = (state.path:match("%.([%w]+)$") or "")
    if not VIDEO_EXT[ext:lower()] then return nil, "Not a recognized video file type." end

    local folder = dirname(state.path)
    local plan = { source = state.path, folder = folder, target = join(folder, base .. "." .. ext) }
    if plan.target == plan.source then return nil, "The file already has this name." end
    if not file_exists(plan.source) then return nil, "Source file not found. Read the current file again." end
    local case_only = is_windows and plan.target:lower() == plan.source:lower()
    if not case_only and file_exists(plan.target) then
        return nil, "Destination already exists. Nothing will be overwritten."
    end
    return plan
end

local function update_preview()
    local plan, err = build_plan()
    state.plan = plan
    if not plan then
        ui.preview:set_text("<b>Not ready:</b> " .. escape_html(err))
    else
        ui.preview:set_text("<p><b>From</b><br>" .. escape_html(plan.source) .. "</p>"
            .. "<p><b>Folder (unchanged)</b><br>" .. escape_html(plan.folder) .. "</p>"
            .. "<p><b>New name</b><br>" .. escape_html(basename(plan.target)) .. "</p>")
    end
    dlg:update()
    return plan
end

---------------------------------------------------------------- mode

local function add_mode_dropdown()
    ui.mode = dlg:add_dropdown(2, 2, 2, 1)
    -- VLC selects the first entry added, so add the current mode first.
    local names = { [TV] = "TV Shows", [MOVIE] = "Movies" }
    ui.mode:add_value(names[mode], mode)
    local other = mode == TV and MOVIE or TV
    ui.mode:add_value(names[other], other)
end

local function add_mode_fields()
    if mode == TV then
        ui.fields = {
            dlg:add_label("Season:", 1, 8, 1, 1),
            dlg:add_text_input("", 2, 8, 1, 1),
            dlg:add_label("Episode:", 3, 8, 1, 1),
            dlg:add_text_input("", 4, 8, 1, 1),
            dlg:add_label("Episode title:", 1, 9, 1, 1),
            dlg:add_text_input("", 2, 9, 3, 1)
        }
        ui.season, ui.episode, ui.episode_title = ui.fields[2], ui.fields[4], ui.fields[6]
        ui.year = nil
    else
        ui.fields = {
            dlg:add_label("Release year:", 1, 8, 1, 1),
            dlg:add_text_input("", 2, 8, 1, 1)
        }
        ui.year = ui.fields[2]
        ui.season, ui.episode, ui.episode_title = nil, nil, nil
    end
    ui.name_label:set_text(mode == TV and "Show name:" or "Movie title:")
end

-- Swap the on-screen fields. Returns true if the mode changed.
local function set_mode(new_mode)
    if new_mode == mode then return false end
    mode = new_mode
    for _, w in ipairs(ui.fields) do dlg:del_widget(w) end
    dlg:del_widget(ui.mode)
    add_mode_dropdown()
    add_mode_fields()
    ui.show_name:set_text("")
    ui.matches:clear()
    state = {}
    settings.mode = mode
    save_settings()
    ui.preview:set_text("Preview appears here.")
    dlg:update()
    return true
end

---------------------------------------------------------------- lookup

local function match_label(match)
    return match.name .. (match.year and (" (" .. match.year .. ")") or "")
end

local function apply_match(match, warning)
    state.match = match
    state.fetched_title, state.fetched_key = nil, nil
    ui.show_name:set_text(sanitize(match.name))
    local label = match_label(match)

    if mode == MOVIE then
        ui.year:set_text(match.year or "")
        status("Matched " .. label .. ". Check the preview.")
        return update_preview()
    end

    ui.episode_title:set_text("")
    local season = number_field(ui.season, 9999)
    local episode = number_field(ui.episode, 9999)
    if not season or not episode then
        status("Matched " .. label .. ". Enter season and episode, then Use selected match.")
        return update_preview()
    end

    local data, err = tmdb_request(string.format("tv/%d/season/%d/episode/%d", match.id, season, episode))
    if data and data.name then
        state.fetched_title = sanitize(data.name)
        state.fetched_key = lookup_key()
        ui.episode_title:set_text(state.fetched_title)
        status(string.format("Matched %s, S%02dE%02d. Check the preview.", label, season, episode)
            .. (warning and ("\n" .. warning) or ""))
    else
        status("Matched " .. label .. ", but no episode title. " .. (err or ""))
    end
    update_preview()
end

local function search_tmdb()
    local name, typed_year = clean_show(ui.show_name:get_text())
    if name == "" then return status("Enter a name to search for.") end
    local year = typed_year or (name == state.inferred and state.year) or nil
    if mode == MOVIE then
        local field = trim(ui.year:get_text())
        year = field:match("^%d%d%d%d$") or typed_year
    end

    status("Searching TMDB...")
    local kind = mode == MOVIE and "movie" or "tv"
    local year_param = mode == MOVIE and "primary_release_year" or "first_air_date_year"
    local query = "query=" .. url_encode(name)
    local data, err = tmdb_request("search/" .. kind, query .. (year and ("&" .. year_param .. "=" .. year) or ""))
    if data and year and not (data.results and data.results[1]) then
        data, err = tmdb_request("search/" .. kind, query)   -- the year may be wrong
    end
    if not data then return status(err) end

    state.results, state.match = {}, nil
    ui.matches:clear()
    for i, r in ipairs(data.results or {}) do
        if i > 8 then break end
        local match = { id = r.id, name = r.title or r.name,
            year = year_of(r.release_date or r.first_air_date) }
        state.results[i] = match
        ui.matches:add_value(match_label(match), i)
    end
    if not state.results[1] then return status("No TMDB match. Edit the name and retry.") end
    apply_match(state.results[1])
end

local function use_selected_match()
    local match = state.results and state.results[ui.matches:get_value()]
    if not match then return status("Search first, then pick a match.") end
    apply_match(match)
end

local function load_file()
    local item = current_item()
    local path = current_path()
    state = { path = path }
    ui.matches:clear()
    ui.show_name:set_text("")
    for i = 2, #ui.fields, 2 do ui.fields[i]:set_text("") end
    if not path then
        status(item and "Current media is not a local file." or "Nothing is loaded. Play a local video first.")
        return update_preview()
    end

    local name = basename(path)
    local stem = name:gsub("%.[%w]+$", "")

    if mode == MOVIE then
        local title, year = parse_movie(stem)
        ui.show_name:set_text(title)
        ui.year:set_text(year or "")
        status("Loaded: " .. name)
    else
        local season, episode, prefix, multi = parse_episode(stem)
        state.multi = multi
        local parent = dirname(path)
        local series_dir = is_season_folder(basename(parent)) and dirname(parent) or parent
        local show_name, year = clean_show(prefix or stem)
        if show_name == "" then show_name, year = clean_show(basename(series_dir)) end
        state.inferred, state.year = show_name, year
        ui.show_name:set_text(show_name)
        ui.season:set_text(season and tostring(season) or "")
        ui.episode:set_text(episode and tostring(episode) or "")
        status("Loaded: " .. name .. (season and "" or "\nNo SxxEyy found. Enter season and episode."))
    end

    update_preview()
    return true
end

-- A link decides the mode: /movie/ links switch to Movies, /tv/ links to TV.
local function apply_link()
    local kind, id, season, episode = parse_link(ui.link:get_text())
    if not kind then return status("Paste a themoviedb.org movie or TV link.") end

    local switched = set_mode(kind)
    local path = current_path()
    if path and (switched or path ~= state.path) then load_file() end

    status("Reading from TMDB...")
    local data, err = tmdb_request((kind == MOVIE and "movie/" or "tv/") .. id)
    local name = data and (data.title or data.name)
    if not name then return status(err or "Not found on TMDB.") end
    local match = { id = id, name = name, year = year_of(data.release_date or data.first_air_date) }
    state.results = { match }
    ui.matches:clear()
    ui.matches:add_value(match_label(match), 1)

    if kind == MOVIE then return apply_match(match) end

    local file_season = number_field(ui.season, 9999)
    local file_episode = number_field(ui.episode, 9999)
    local differs = (season and file_season and season ~= file_season)
        or (episode and file_episode and episode ~= file_episode)
    if season then ui.season:set_text(tostring(season)) end
    if episode then ui.episode:set_text(tostring(episode)) end

    apply_match(match, differs and string.format(
        "Warning: the file was read as S%02dE%02d, not what the link says.",
        file_season or 0, file_episode or 0))
end

-- Button: take a newly copied link from the clipboard, else use the box.
local function use_link()
    local copied = clipboard_link()
    if copied and (trim(ui.link:get_text()) == "" or copied ~= seen_link) then
        ui.link:set_text(copied)
        seen_link = copied
    end
    apply_link()
end

local function read_file()
    set_mode(ui.mode:get_value())
    -- A copied link is filled in, unless it was already used for a rename.
    local copied = clipboard_link()
    local is_new = copied and copied ~= settings.used_link
    if is_new then
        set_mode((parse_link(copied)) or mode)
        ui.link:set_text(copied)
        seen_link = copied
    else
        -- Do not let a leftover link of the other type linger.
        local kind = parse_link(ui.link:get_text())
        if kind and kind ~= mode then ui.link:set_text("") end
    end
    if not load_file() then return end
    if trim(ui.token:get_text()) == "" then return end
    if is_new then
        apply_link()
    elseif mode == MOVIE or not state.multi then
        search_tmdb()
    end
end

local function switch_mode()
    if not set_mode(ui.mode:get_value()) then return end
    ui.link:set_text("")
    if current_item() then read_file() end
end

-- VLC dropdowns send no change event, so buttons check the selection first.
local function guarded(action)
    return function()
        if ui.mode:get_value() ~= mode then
            switch_mode()
            return status("Mode switched. Check the fields, then press the button again.")
        end
        action()
    end
end

---------------------------------------------------------------- renaming

local function base64(data)
    local chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    local out = {}
    for i = 1, #data, 3 do
        local a, b, c = data:byte(i, i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        for j = 1, 4 do
            local k = math.floor(n / 64 ^ (4 - j)) % 64 + 1
            out[#out + 1] = chars:sub(k, k)
        end
        if not b then out[#out - 1] = "=" end
        if not c then out[#out] = "=" end
    end
    return table.concat(out)
end

local function apply_rename(plan)
    if is_windows then
        -- Lua's os.rename mangles non-ASCII names on Windows, so use .NET.
        -- Paths travel as base64, which also rules out quoting problems.
        local function arg(p)
            return "[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('" .. base64(p) .. "'))"
        end
        pcall(vlc.playlist.stop)  -- release VLC's lock
        local script = "$ErrorActionPreference='Stop'; $s=" .. arg(plan.source)
            .. "; $d=" .. arg(plan.target)
            .. "; foreach($i in 1..10){ try { [IO.File]::Move($s,$d); exit 0 }"
            .. " catch { Start-Sleep -Milliseconds 300 } }; exit 1"
        os.execute('powershell -NoProfile -NonInteractive -Command "' .. script .. '"')
    else
        local ok, err = os.rename(plan.source, plan.target)
        if not ok then return false, tostring(err) end
    end
    if file_exists(plan.target) then return true end
    return false, "The file could not be renamed. Check permissions and whether it is in use."
end

local function rename_file()
    local shown = state.plan
    local path = current_path()
    if path and state.path and path ~= state.path then
        return status("VLC is now on a different file. Read the current file again.")
    end
    local plan = update_preview()
    if not plan then return status("Cannot rename. See the preview for the reason.") end
    if not shown or shown.source ~= plan.source or shown.target ~= plan.target then
        return status("The plan changed. Check the new preview, then press Rename again.")
    end

    local ok, err = apply_rename(plan)
    if not ok then return status("Rename failed: " .. err) end
    state.path, state.plan = nil, nil
    local link = trim(ui.link:get_text())
    if link ~= "" then
        settings.used_link = link
        save_settings()
        ui.link:set_text("")
    end
    ui.preview:set_text("<b>Done.</b><br>" .. escape_html(plan.target))
    status("Renamed. Open the renamed file to play it again.")
end

---------------------------------------------------------------- dialog

function activate()
    is_windows = package.config:sub(1, 1) == "\\"
    state, seen_link = {}, nil
    load_settings()
    mode = settings.mode or TV
    dlg = vlc.dialog("Show Metadata + Jellyfin Renamer")
    ui = {}
    -- add_*(..., column, row, column_span, row_span)
    ui.status = dlg:add_label("Ready.", 1, 1, 4, 1)
    dlg:add_label("Type:", 1, 2, 1, 1)
    add_mode_dropdown()
    dlg:add_button("Switch", switch_mode, 4, 2, 1, 1)
    dlg:add_label("TMDB key / token:", 1, 3, 1, 1)
    ui.token = dlg:add_password(settings.token or TMDB_TOKEN, 2, 3, 2, 1)
    dlg:add_button("Forget key", forget_key, 4, 3, 1, 1)
    dlg:add_button("Read current file and look up", read_file, 1, 4, 4, 1)

    dlg:add_label("Or paste TMDB link:", 1, 5, 1, 1)
    ui.link = dlg:add_text_input("", 2, 5, 2, 1)
    dlg:add_button("Paste / use link", use_link, 4, 5, 1, 1)

    ui.name_label = dlg:add_label("Show name:", 1, 6, 1, 1)
    ui.show_name = dlg:add_text_input("", 2, 6, 2, 1)
    dlg:add_button("Search TMDB", guarded(search_tmdb), 4, 6, 1, 1)
    dlg:add_label("TMDB match:", 1, 7, 1, 1)
    ui.matches = dlg:add_dropdown(2, 7, 2, 1)
    dlg:add_button("Use selected match", guarded(use_selected_match), 4, 7, 1, 1)

    add_mode_fields()   -- rows 8 and 9

    ui.preview = dlg:add_html("Preview appears here.", 1, 10, 4, 4)
    dlg:add_button("Update preview", guarded(update_preview), 1, 14, 2, 1)
    dlg:add_button("Rename file", guarded(rename_file), 3, 14, 2, 1)
    dlg:show()

    if current_item() then read_file() end
end

function deactivate()
    if dlg then dlg:delete() end
    dlg, ui, state = nil, nil, {}
end

function close()
    vlc.deactivate()
end

-- Fields are left alone on track changes; rename_file() checks for a mismatch.
function input_changed() end
