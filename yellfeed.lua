addon.name    = 'yellfeed';
addon.author  = 'HuntPartner';
addon.version = '1.0.0';
addon.desc    = 'Displays HorizonXI server yells from the web feed in an ImGui overlay.';

require('common');
local imgui = require('imgui');
local settings = require('settings');
local chat = require('chat');

-- Non-blocking HTTPS (same lib tycoon uses)
local nbr = require('nonBlockingRequests');

------------------------------------------------------------
-- Settings
------------------------------------------------------------
local default_settings = T{
    visible       = { true },
    opacity       = { 0.8 },   -- window background transparency (0.0-1.0)
    echo_chat     = { false },  -- pipe yells into game chat log
    poll_interval = 20,        -- seconds between API polls
    max_messages  = 80,        -- max yells to keep in buffer
    show_timestamp= true,
    window_width  = 450,
    window_height = 320,
    filter        = '',        -- text filter (case-insensitive)
    categories    = T{         -- color-coded keyword groups
        lfp  = true,
        wts  = true,
        wtb  = true,
        tele = true,
    },
};

local cfg = settings.load(default_settings);

------------------------------------------------------------
-- State
------------------------------------------------------------
local yells = {};              -- buffer of yell entries
local last_date = 0;           -- most recent timestamp seen
local last_poll = 0;           -- os.clock() of last poll
local poll_error = nil;        -- last error string or nil
local is_polling = false;
local filter_buf = { cfg.filter or '' };
local auto_scroll = true;

------------------------------------------------------------
-- Colors for categories
------------------------------------------------------------
local colors = {
    lfp      = { 0.4, 1.0, 0.4, 1.0 },   -- green
    wts      = { 1.0, 0.85, 0.2, 1.0 },   -- gold
    wtb      = { 0.3, 0.8, 1.0, 1.0 },    -- cyan
    tele     = { 0.8, 0.5, 1.0, 1.0 },    -- purple
    default  = { 1.0, 1.0, 1.0, 1.0 },    -- white
    speaker  = { 1.0, 0.75, 0.3, 1.0 },   -- orange
    time     = { 0.6, 0.6, 0.6, 1.0 },    -- gray
};

------------------------------------------------------------
-- Helpers
------------------------------------------------------------
local function categorize(msg)
    local lower = msg:lower();
    if lower:find('looking for party') or lower:find('looking for members') or lower:find('lfp') or lower:find('lfm') then
        return 'lfp';
    elseif lower:find('wts') or lower:find('selling') then
        return 'wts';
    elseif lower:find('wtb') or lower:find('buying') then
        return 'wtb';
    elseif lower:find('teleport') or lower:find('tele') then
        return 'tele';
    end
    return 'default';
end

local function format_time(timestamp_ms)
    local t = math.floor(timestamp_ms / 1000);
    return os.date('%H:%M', t);
end

-- Simple JSON array parser for the yells response
local function parse_yells_json(raw)
    local results = {};
    for obj in raw:gmatch('{(.-)}') do
        local date = obj:match('"date"%s*:%s*(%d+)');
        local speaker = obj:match('"speaker"%s*:%s*"([^"]*)"');
        local message = obj:match('"message"%s*:%s*"(.-)"');
        if date and speaker and message then
            message = message:gsub('\\n', '\n'):gsub('\\"', '"'):gsub('\\\\', '\\');
            speaker = speaker:gsub('\\n', '\n'):gsub('\\"', '"'):gsub('\\\\', '\\');
            table.insert(results, {
                date = tonumber(date),
                speaker = speaker,
                message = message,
            });
        end
    end
    return results;
end

------------------------------------------------------------
-- Process API response (callback from non-blocking HTTP)
------------------------------------------------------------
local function on_yells_response(body, err, status_code)
    is_polling = false;

    if err or not body then
        poll_error = tostring(err or 'no response');
        return;
    end

    if status_code and status_code ~= 200 then
        poll_error = string.format('HTTP %d', status_code);
        return;
    end

    poll_error = nil;
    local parsed = parse_yells_json(body);
    if not parsed or #parsed == 0 then return; end

    -- Sort by date ascending
    table.sort(parsed, function(a, b) return a.date < b.date; end);

    local new_count = 0;
    for _, entry in ipairs(parsed) do
        if entry.date > last_date then
            local y = {
                date    = entry.date,
                speaker = entry.speaker,
                message = entry.message,
                cat     = categorize(entry.message),
                time_str= format_time(entry.date),
            };
            table.insert(yells, y);
            new_count = new_count + 1;

            -- Echo to game chat if enabled
            if cfg.echo_chat[1] then
                local msg = chat.header('Yell')
                    :append(chat.color1(53, y.speaker))
                    :append(chat.message(': ' .. y.message));
                print(msg);
            end
        end
    end

    -- Update watermark
    if #parsed > 0 then
        local max_date = parsed[#parsed].date;
        if max_date > last_date then
            last_date = max_date;
        end
    end

    -- Trim buffer
    while #yells > cfg.max_messages do
        table.remove(yells, 1);
    end

    if new_count > 0 then
        auto_scroll = true;
    end
end

------------------------------------------------------------
-- HTTP Poll (non-blocking)
------------------------------------------------------------
local function poll_yells()
    if is_polling then return; end
    is_polling = true;
    poll_error = nil;

    nbr.get(
        'https://api.horizonxi.com/api/v1/misc/yells',
        { ['Accept'] = 'application/json' },
        on_yells_response
    );
end

------------------------------------------------------------
-- Addon lifecycle
------------------------------------------------------------
ashita.events.register('load', 'yellfeed_load', function()
    print('[YellFeed] Loaded - polling HorizonXI yells every ' .. cfg.poll_interval .. 's.');
    print('[YellFeed] Commands: /yf show | /yf hide | /yf poll | /yf filter <text>');
    poll_yells();
    last_poll = os.clock();
end);

ashita.events.register('unload', 'yellfeed_unload', function()
    settings.save();
end);

------------------------------------------------------------
-- Commands
------------------------------------------------------------
ashita.events.register('command', 'yellfeed_command', function(e)
    local args = e.command:args();
    if #args == 0 or (args[1] ~= '/yellfeed' and args[1] ~= '/yf') then
        return;
    end

    e.blocked = true;
    local cmd = args[2] and args[2]:lower() or 'toggle';

    if cmd == 'show' then
        cfg.visible[1] = true;
        print('[YellFeed] Window shown.');
    elseif cmd == 'hide' then
        cfg.visible[1] = false;
        print('[YellFeed] Window hidden.');
    elseif cmd == 'toggle' then
        cfg.visible[1] = not cfg.visible[1];
    elseif cmd == 'poll' then
        poll_yells();
        last_poll = os.clock();
        print('[YellFeed] Manual poll triggered.');
    elseif cmd == 'clear' then
        yells = {};
        last_date = 0;
        print('[YellFeed] Buffer cleared.');
    elseif cmd == 'filter' then
        local f = '';
        for i = 3, #args do
            f = f .. (i > 3 and ' ' or '') .. args[i];
        end
        cfg.filter = f;
        filter_buf[1] = f;
        print('[YellFeed] Filter set to: ' .. (f == '' and '(none)' or f));
    elseif cmd == 'interval' then
        local n = tonumber(args[3]);
        if n and n >= 5 then
            cfg.poll_interval = n;
            print('[YellFeed] Poll interval set to ' .. n .. 's.');
        else
            print('[YellFeed] Usage: /yf interval <seconds> (min 5)');
        end
    else
        print('[YellFeed] Commands: show, hide, toggle, poll, clear, filter <text>, interval <sec>');
    end

    settings.save();
end);

------------------------------------------------------------
-- Render + periodic poll (non-blocking)
------------------------------------------------------------
ashita.events.register('d3d_present', 'yellfeed_render', function()
    -- Advance any in-flight HTTP requests
    nbr.processAll();

    -- Poll on interval
    local now = os.clock();
    if now - last_poll >= cfg.poll_interval then
        last_poll = now;
        poll_yells();
    end

    -- Don't render if hidden
    if not cfg.visible[1] then return; end

    -- Apply background transparency (only affects window bg, not text)
    local alpha = cfg.opacity[1] or 0.8;
    imgui.PushStyleColor(ImGuiCol_WindowBg, { 0.06, 0.06, 0.06, alpha });
    imgui.PushStyleColor(ImGuiCol_ChildBg, { 0.04, 0.04, 0.04, alpha * 0.5 });

    -- ImGui window
    imgui.SetNextWindowSize({ cfg.window_width, cfg.window_height }, ImGuiCond_FirstUseEver);
    if imgui.Begin('YellFeed##yellfeed_main', cfg.visible, ImGuiWindowFlags_None) then

        -- Opacity slider
        imgui.PushItemWidth(100);
        if imgui.SliderFloat('##opacity', cfg.opacity, 0.1, 1.0, ('BG %d%%%%'):format(cfg.opacity[1] * 100)) then
            -- clamp
            if cfg.opacity[1] < 0.1 then cfg.opacity[1] = 0.1; end
            settings.save();
        end
        imgui.PopItemWidth();
        imgui.SameLine();

        -- Filter bar
        imgui.PushItemWidth(-80);
        if imgui.InputText('Filter', filter_buf, 256) then
            cfg.filter = filter_buf[1];
        end
        imgui.PopItemWidth();
        imgui.SameLine();
        if imgui.SmallButton('X') then
            filter_buf[1] = '';
            cfg.filter = '';
        end
        imgui.SameLine();
        -- Chat echo toggle
        if cfg.echo_chat[1] then
            imgui.PushStyleColor(ImGuiCol_Button, { 0.2, 0.7, 0.3, 1.0 });
        else
            imgui.PushStyleColor(ImGuiCol_Button, { 0.4, 0.4, 0.4, 1.0 });
        end
        if imgui.SmallButton('Chat') then
            cfg.echo_chat[1] = not cfg.echo_chat[1];
            settings.save();
        end
        imgui.PopStyleColor();

        -- Status line
        local status = string.format('%d yells | poll %ds', #yells, cfg.poll_interval);
        if is_polling then
            status = status .. ' | fetching...';
        end
        if poll_error then
            status = status .. ' | ERR: ' .. poll_error;
        end
        imgui.TextDisabled(status);
        imgui.Separator();

        -- Yell list
        imgui.BeginChild('yell_list', { 0, 0 }, false, ImGuiWindowFlags_None);

        local filter_lower = cfg.filter:lower();
        for _, y in ipairs(yells) do
            local show = true;
            if filter_lower ~= '' then
                show = y.speaker:lower():find(filter_lower, 1, true)
                    or y.message:lower():find(filter_lower, 1, true);
            end
            -- Category filter
            if show and y.cat ~= 'default' and not cfg.categories[y.cat] then
                show = false;
            end

            if show then
                -- Timestamp
                if cfg.show_timestamp then
                    imgui.TextColored(colors.time, y.time_str);
                    imgui.SameLine();
                end
                -- Speaker name
                imgui.TextColored(colors.speaker, y.speaker .. ':');
                imgui.SameLine();
                -- Message (colored by category)
                local col = colors[y.cat] or colors.default;
                imgui.TextColored(col, y.message);
            end
        end

        -- Auto-scroll to bottom on new messages
        if auto_scroll then
            imgui.SetScrollHereY(1.0);
            auto_scroll = false;
        end

        imgui.EndChild();
    end
    imgui.End();
    imgui.PopStyleColor(2);
end);
