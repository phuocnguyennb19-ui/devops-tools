local typedefs = require "kong.db.schema.typedefs"

return {
  name = "path-traversal-guard",
  fields = {
    { protocols = typedefs.protocols_http },
    { config = { type = "record", fields = {} } },
  },
}
