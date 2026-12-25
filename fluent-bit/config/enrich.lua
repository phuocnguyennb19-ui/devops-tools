-- Adds container name and compose project/service to each log record, read from Docker's config.v2.json next to the
-- log file. That file also holds the container's env vars: only the fields below are extracted.
local CONTAINERS = "/var/lib/docker/containers/"
local TTL = 300 -- seconds; picks up renamed containers
local cache = {}

local function read_meta(id)
    local f = io.open(CONTAINERS .. id .. "/config.v2.json", "r")
    if not f then return {} end
    local s = f:read("*a")
    f:close()
    return {
        -- Container names start with "/"; volume names in the same file do not.
        name = s:match('"Name":"/([^"]+)"'),
        project = s:match('"com%.docker%.compose%.project":"([^"]*)"'),
        service = s:match('"com%.docker%.compose%.service":"([^"]*)"'),
        exclude = s:match('"fluent%-bit%.exclude":"([^"]*)"') == "true",
    }
end

local function meta(id)
    local now = os.time()
    local m = cache[id]
    if m and m.expires > now then return m end
    -- Drop expired entries so removed containers do not pile up.
    for k, v in pairs(cache) do
        if v.expires <= now then cache[k] = nil end
    end
    m = read_meta(id)
    m.expires = now + TTL
    cache[id] = m
    return m
end

-- Return codes: -1 = drop the record, 2 = record changed, timestamp kept.
function enrich_log(tag, timestamp, record)
    local id = (record.log_path or ""):match("/(%x+)/[^/]+$")
    local m = id and meta(id) or {}
    if m.exclude then return -1, timestamp, record end
    local message = (record.log or ""):gsub("[\r\n]+$", "")
    if message == "" then return -1, timestamp, record end
    return 2, timestamp, {
        message = message,
        stream = record.stream,
        container_id = id and id:sub(1, 12),
        container_name = m.name,
        compose_project = m.project,
        compose_service = m.service,
    }
end

-- One object per metric type, so the fields of cpu, memory and container never collide.
function enrich_metric(tag, timestamp, record)
    local kind = tag:match("([^.]+)$")
    if record.name then record.name = record.name:gsub("^/", "") end
    return 2, timestamp, { metric = kind, [kind] = record }
end
