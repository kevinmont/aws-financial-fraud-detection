function handler(event) {
    var request = event.request;
    var uri = request.uri;
    var detailPath = /^\/transactions\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/?$/;
    if (uri === "/" || uri === "/auth/callback" || uri === "/transactions" || uri === "/alerts" || detailPath.test(uri)) {
        request.uri = "/index.html";
    }
    return request;
}
