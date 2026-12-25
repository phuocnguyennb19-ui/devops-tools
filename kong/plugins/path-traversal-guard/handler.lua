local MAX_DECODE_PASSES = 5

local PathTraversalGuard = {
  PRIORITY = 1000000, -- same as pre-function: runs before every other plugin
  VERSION = "1.0.0",
}

local function has_traversal(path)
  return path:find("../", 1, true) ~= nil
    or path:find("..\\", 1, true) ~= nil
    or path:find("%.%.$") ~= nil
end

local function reject(raw)
  kong.log.err("path traversal blocked: ", raw)
  return kong.response.exit(400, { message = "Not Found" })
end

function PathTraversalGuard:access()
  local raw = kong.request.get_raw_path()
  local decoded = raw

  -- Decode repeatedly to catch nested encoding (%252e%252e%252f).
  for _ = 1, MAX_DECODE_PASSES do
    if has_traversal(decoded) then
      return reject(raw)
    end

    local next_decoded = ngx.unescape_uri(decoded)
    if next_decoded == decoded then
      return
    end
    decoded = next_decoded
  end

  if has_traversal(decoded) then
    return reject(raw)
  end
end

return PathTraversalGuard
