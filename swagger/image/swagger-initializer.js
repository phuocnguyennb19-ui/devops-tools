// Replaces the upstream initializer, which the swaggerapi/swagger-ui image rewrites at every start. The list of
// API specs comes from swagger-config.json, mounted read-only from config/ (no rebuild to change it).
// - queryConfigEnabled: false  ?url= / ?configUrl= in the address bar cannot load another spec (phishing, XSS)
// - validatorUrl: "none"       spec URLs are not sent to the public validator.swagger.io
window.onload = function () {
  window.ui = SwaggerUIBundle({
    configUrl: "swagger-config.json",
    dom_id: "#swagger-ui",
    deepLinking: true,
    queryConfigEnabled: false,
    validatorUrl: "none",
    presets: [SwaggerUIBundle.presets.apis, SwaggerUIStandalonePreset],
    plugins: [SwaggerUIBundle.plugins.DownloadUrl],
    layout: "StandaloneLayout",
  });
};
