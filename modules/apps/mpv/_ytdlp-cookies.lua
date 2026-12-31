-- Resolve which browser yt-dlp should read cookies from.
-- Priority: MPV_YTDLP_BROWSER env var > $BROWSER env var.
-- Set MPV_YTDLP_BROWSER="" to disable cookie passthrough entirely.
-- Skips silently if cookies-from-browser is already in ytdl-raw-options (CLI flag).

local option_name = "cookies-from-browser"
local override_env = "MPV_YTDLP_BROWSER"
local browser_env = "BROWSER"
local log_prefix = "ytdlp_cookies"

local utils = require("mp.utils")
local ytdlp_browsers = {
  ["brave"] = true,
  ["chrome"] = true,
  ["chromium"] = true,
  ["edge"] = true,
  ["firefox"] = true,
  ["opera"] = true,
  ["vivaldi"] = true,
  ["whale"] = true,
}


-- yt-dlp reads a LibreWolf profile as a Firefox one, and takes the last used
-- Firefox profile when none is named.
local gecko_profiles = {
  firefox = ".mozilla/firefox/primary",
  librewolf = ".librewolf/primary",
}

local function resolve_browser()
  local override = os.getenv(override_env)
  if override and not gecko_profiles[override] and override ~= "ungoogled-chromium" then
    return override
  end
  local command = override or (os.getenv(browser_env) or ""):match("^%S+") or ""
  local name = command:match("[^/]+$") or ""
  if gecko_profiles[name] then
    local profile = os.getenv("HOME") .. "/" .. gecko_profiles[name]
    if utils.file_info(profile .. "/cookies.sqlite") then
      return "firefox:" .. profile
    end
  elseif name == "ungoogled-chromium" then
    return "chromium"
  elseif ytdlp_browsers[name] then
    return name
  end
  -- yt-dlp fails on a browser that it does not know.
  return ""
end

local existing = mp.get_property("ytdl-raw-options") or ""
if not existing:find(option_name, 1, true) then
  local browser = resolve_browser()
  if browser ~= "" then
    mp.msg.info(log_prefix .. ": " .. option_name .. "=" .. browser)
    mp.commandv("change-list", "ytdl-raw-options", "append", option_name .. "=" .. browser)
  else
    mp.msg.verbose(log_prefix .. ": no browser resolved, skipping cookie passthrough")
  end
end
