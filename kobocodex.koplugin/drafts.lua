-- Local JSON checkpoints. The opaque book ID is the only book metadata in the filename.
local ffi = require("ffi")
ffi.cdef[[int mkstemp(char *); long write(int, const void *, unsigned long); int fsync(int); int close(int);]]
local Drafts = {}
local LIMIT = 4 * 1024 * 1024
local function path(scope)
    assert(scope == "general" or (#scope == 32 and scope:match("^[a-f0-9]+$")), "Invalid draft scope")
    local directory = require("datastorage"):getSettingsDir()
    return directory .. "/kobocodex-draft-" .. scope .. ".json", directory
end

function Drafts.load(scope)
    local filename = path(scope)
    local file, err, code = io.open(filename, "rb")
    if not file then
        if code == 2 then return end
        error(err)
    end
    local raw = file:read(LIMIT+1)
    assert(file:close())
    assert(raw and #raw <= LIMIT, "Invalid draft size")
    local data = require("json").decode(raw)
    assert(type(data) == "table" and data.version == 1 and type(data.text) == "string", "Invalid draft")
    assert(data.request_id == nil or type(data.request_id) == "string")
    assert(data.pending_text == nil or type(data.pending_text) == "string")
    if data.last_recognition then
        assert(type(data.last_recognition) == "table" and type(data.last_recognition.text) == "string"
            and type(data.last_recognition.base) == "string")
    end
    if data.ink then
        local ink = data.ink
        assert(type(ink) == "table" and type(ink.width) == "number" and ink.width > 0 and ink.width <= 8192
            and type(ink.height) == "number" and ink.height > 0 and ink.height <= 8192
            and type(ink.version) == "number" and type(ink.strokes) == "table" and #ink.strokes <= 1000, "Invalid ink")
        local count = 0
        for _, stroke in ipairs(ink.strokes) do
            assert(type(stroke) == "table")
            count = count + #stroke
            assert(count <= 20000)
            for _, point in ipairs(stroke) do
                assert(type(point) == "table" and type(point[1]) == "number" and point[1] >= 0 and point[1] < ink.width
                    and type(point[2]) == "number" and point[2] >= 0 and point[2] < ink.height)
            end
        end
    end
    return data
end

function Drafts.save(scope, data)
    local filename, directory = path(scope)
    local sync = require("ffi/util")
    if data.text == "" and not data.ink and not data.request_id then
        local removed, err, code = os.remove(filename)
        if not removed and code == 2 then return end
        assert(removed, err)
    else
        local payload = require("json").encode(data)
        assert(#payload <= LIMIT, "Draft is too large to checkpoint")
        local template = filename .. ".XXXXXX"
        local name = ffi.new("char[?]", #template+1, template)
        local fd = ffi.C.mkstemp(name)
        assert(fd >= 0, "Cannot create draft checkpoint")
        local temp = ffi.string(name)
        local ok, err = pcall(function()
            local bytes = ffi.cast("const char *", payload)
            local offset = 0
            while offset < #payload do
                local written = tonumber(ffi.C.write(fd, bytes+offset, #payload-offset))
                assert(written > 0, "Draft write failed")
                offset = offset + written
            end
            assert(ffi.C.fsync(fd) == 0, "Draft sync failed")
        end)
        local closed = ffi.C.close(fd) == 0
        if not ok or not closed then os.remove(temp); error(err or "Draft close failed") end
        local renamed, err = os.rename(temp, filename)
        if not renamed then os.remove(temp); error(err) end
    end
    assert(sync.fsyncDirectory(directory))
end
return Drafts
