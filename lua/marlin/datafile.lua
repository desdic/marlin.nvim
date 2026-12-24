local M = {}

local uv = vim.uv

local LOCK_TIMEOUT_MS = 1000 -- how long to wait for another instance
local LOCK_STALE_SEC = 10 -- a lock older than this was left behind by a crash

-- Only one instance at a time may read, change and write the datafile
local acquire_lock = function(lockfile)
    local deadline = uv.hrtime() + LOCK_TIMEOUT_MS * 1e6
    repeat
        local fd, _, code = uv.fs_open(lockfile, "wx", 384)
        if fd then
            uv.fs_close(fd)
            return true
        end
        if code ~= "EEXIST" then
            return false
        end

        local stat = uv.fs_stat(lockfile)
        if stat and os.time() - stat.mtime.sec > LOCK_STALE_SEC then
            uv.fs_unlink(lockfile)
        else
            uv.sleep(10)
        end
    until uv.hrtime() > deadline
    return false
end

-- Write to a temporary file and rename it, so readers never see a partial file
local write_atomic = function(filename, content)
    local target = uv.fs_realpath(filename) or filename -- keep symlinks intact
    local stat = uv.fs_stat(target)
    local tmpfile = string.format("%s.%d.tmp", target, uv.os_getpid())

    local fd, err = uv.fs_open(tmpfile, "w", stat and stat.mode % 512 or 438)
    if not fd then
        return false, err
    end

    local written, write_err = uv.fs_write(fd, content)
    uv.fs_close(fd)
    if written ~= #content then
        uv.fs_unlink(tmpfile)
        return false, write_err or "short write"
    end

    local ok, rename_err = uv.fs_rename(tmpfile, target)
    if not ok then
        uv.fs_unlink(tmpfile)
        return false, rename_err
    end
    return true
end

M.read_config = function(datafile)
    local fd = uv.fs_open(datafile, "r", 438)
    if fd then
        local stat = uv.fs_fstat(fd)
        local data = uv.fs_read(fd, stat.size, 0)
        uv.fs_close(fd)
        if not data or data == "" then
            return {}
        end
        return vim.fn.json_decode(data)
    end
    return {}
end

local update = function(opts, project, localdata)
    local data = M.read_config(opts.datafile)
    data[project] = localdata

    -- If we have no more files we remove the project
    if #data[project]["files"] == 0 then
        data[project] = nil
    end

    local ok, err = write_atomic(opts.datafile, vim.fn.json_encode(data))
    if not ok then
        vim.notify("Unable to write " .. opts.datafile .. ": " .. tostring(err))
    end
end

M.save_data = function(opts, project, localdata)
    if project == nil then
        if not opts.suppress.missing_root then
            vim.notify("project root not found, check FAQ")
        end
        return
    end

    local lockfile = opts.datafile .. ".lock"
    local locked = acquire_lock(lockfile)

    -- Without the lock we still save, the write itself is atomic
    local ok, err = pcall(update, opts, project, localdata)

    if locked then
        uv.fs_unlink(lockfile)
    end
    if not ok then
        error(err, 0)
    end
end

return M
