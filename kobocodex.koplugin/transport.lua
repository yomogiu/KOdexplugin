-- TLS 1.2 with an out-of-band SHA-256 certificate pin, checked BEFORE
-- sending HTTP headers or the device token. No redirects, shell, or plaintext.
local Transport = {}
local function normalize(s) return (s:gsub(":", ""):lower()) end

-- Preserve socket error codes across the worker pipe. Only known connection
-- failures are transient. Never classify a TLS pin, HTTP or config error by
-- matching words in its description.
local function ioResult(value, reason)
    if not value then error(reason or "Bridge I/O failed", 0) end
    return value
end

function Transport.connectionMessage(reason)
    if reason == "connection refused" then
        return "The connection was refused. Check that the Mac bridge is running."
    elseif reason == "network is unreachable" or reason == "host is unreachable" or reason == "no route to host" then
        return "Can't reach the Mac. Check Wi-Fi and the Mac's address."
    elseif reason == "timeout" or reason == "wantread" or reason == "wantwrite" then
        return "The Mac bridge timed out. Check Wi-Fi and make sure the Mac is awake."
    elseif reason == "closed" or reason == "connection reset by peer" or reason == "broken pipe" then
        return "Lost the connection to the Mac. Check Wi-Fi and restart the bridge if needed."
    end
end

function Transport.request(config, method, path, body, revision, wait)
    assert(type(config) == "table", "Missing connection.json")
    assert(type(config.host) == "string" and config.host:match("^[%w][%w%.%-]*$"), "Invalid host")
    assert(type(config.port) == "number" and config.port % 1 == 0 and config.port > 0 and config.port < 65536, "Invalid port")
    assert(type(config.token) == "string" and #config.token == 64 and config.token:match("^[a-f0-9]+$"), "Invalid device token")
    assert(type(config.fingerprint) == "string" and #config.fingerprint == 64 and config.fingerprint:match("^[a-f0-9]+$"), "Invalid certificate pin")
    local id,operation
    if type(path)=="string" then id,operation=path:match("^/v1/documents/([a-f0-9]+)/([a-z]+)$") end
    -- Do not use a generic path/URL API. Scoped routes have an exact opaque ID
    -- and explicit chat operations; arbitrary paths and OCR stay barred.
    local scoped=id and #id==32 and ((method=="GET" and (operation=="state" or operation=="history")) or
        (method=="POST" and (operation=="prompt" or operation=="stop" or operation=="reset" or operation=="reopen")))
    assert(scoped or (method == "GET" and (path == "/v1/state" or path == "/v1/recognize")) or
        (method == "POST" and (path == "/v1/prompt" or path == "/v1/stop" or path == "/v1/reset" or path == "/v1/recognize" or path == "/v1/voice")), "Invalid operation")
    assert(revision == nil or (type(revision) == "string" and #revision <= 64 and revision:match("^[%w%-]+$")), "Invalid revision")
    assert(wait == nil or (wait == true and method == "GET" and (path == "/v1/state" or operation == "state")), "Invalid wait")
    body = body or ""
    assert(#body <= (path == "/v1/recognize" and 800000 or 70000), "Request is too large")
    local socket = require("socket")
    local ssl = require("ssl")
    local conn
    local ok, result = pcall(function()
        conn = assert(socket.tcp())
        conn:settimeout(3)
        ioResult(conn:connect(config.host, config.port))
        -- Trust is the exact USB-installed certificate pin, not the CA store.
        conn = assert(ssl.wrap(conn, { mode = "client", protocol = "tlsv1_2", verify = "none", options = "all",
            ciphers = "ECDHE-RSA-AES128-GCM-SHA256:ECDHE-RSA-AES256-GCM-SHA384" }))
        conn:settimeout(3)
        ioResult(conn:dohandshake())
        local cert = assert(conn:getpeercertificate(), "Missing server certificate")
        local digest = normalize(assert(cert:digest("sha256"), "SHA-256 certificate pinning is unavailable"))
        if digest ~= config.fingerprint then
            error("Server certificate mismatch. No token or prompt was sent. Check the USB pairing file.", 0)
        end
        -- Nothing application-level has been transmitted before this point.
        local request = method .. " " .. path .. " HTTP/1.1\r\nHost: " .. config.host .. ":" .. config.port ..
            (wait and "\r\nX-Kodex-Wait: 1" or "") .. (revision and "\r\nX-Kodex-Revision: " .. revision or "") .. "\r\nAuthorization: Bearer " .. config.token .. "\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: " .. #body .. "\r\n\r\n" .. body
        local deadline = socket.gettime() + 8
        local function budget(awaiting_prompt)
            local remaining = deadline - socket.gettime()
            if remaining <= 0 then error("timeout", 0) end
            -- A cold thread/start and turn/start can exceed one socket timeout.
            -- Allow the first response byte the remaining request budget.
            conn:settimeout(awaiting_prompt and remaining or math.min(3, remaining))
        end
        local i = 1
        while i <= #request do
            budget()
            local last = ioResult(conn:send(request, i))
            assert(last >= i, "Incomplete send")
            i = last + 1
        end
        local header_bytes = 0
        local function line()
            local chars = {}
            while true do
                budget(header_bytes == 0 and (path == "/v1/prompt" or operation == "prompt"))
                local ch = ioResult(conn:receive(1))
                header_bytes = header_bytes + 1
                assert(header_bytes <= 8192, "Response headers too large")
                if ch == "\n" then return table.concat(chars):gsub("\r$", "") end
                chars[#chars + 1] = ch
            end
        end
        local status = tonumber(line():match("^HTTP/1%.[01] (%d%d%d)"))
        assert(status, "Invalid HTTP response")
        local headers = {}
        while true do
            local s = line()
            if s == "" then break end
            local k, v = s:match("^([^:]+):%s*(.-)%s*$")
            assert(k and not headers[k:lower()], "Invalid or duplicate response header")
            headers[k:lower()] = v
        end
        assert(not headers["transfer-encoding"], "Unexpected transfer encoding")
        local len = tonumber(headers["content-length"])
        assert(len and len >= 0 and len % 1 == 0 and len <= 3000000, "Invalid response size")
        local chunks, size = {}, 0
        while size < len do
            budget()
            local chunk = ioResult(conn:receive(math.min(8192, len - size)))
            size = size + #chunk; chunks[#chunks + 1] = chunk
        end
        return { status = status, body = table.concat(chunks) }
    end)
    if conn then pcall(function() conn:close() end) end
    if not ok then error(result, 0) end
    return result
end
return Transport
