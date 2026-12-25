local cjson = require "cjson.safe"

local _M = {}

function _M.json_response(status, data)
    data.request_id = ngx.var.req_id
    ngx.status = status
    ngx.header["Content-Type"] = "application/json"
    ngx.say(cjson.encode(data))
    return ngx.exit(status)
end

return _M
