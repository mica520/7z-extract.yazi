local M = {}

-- Get the selected files that need to be extracted
local get_selected_archives = ya.sync(function()
	local tab = cx.active
	local paths = {}

	if #tab.selected == 0 then
		if tab.current.hovered then
			local url = tostring(tab.current.hovered.url)
			table.insert(paths, url)
		end
	else
		for _, url in pairs(tab.selected) do
			table.insert(paths, tostring(url))
		end
		ya.emit("escape", {})
	end

	return paths
end)

-- 支持的压缩文件扩展名
local archive_extensions = {
	"%.7z$",
	"%.zip$",
	"%.rar$",
	"%.tar$",
	"%.gz$",
	"%.bz2$",
	"%.xz$",
	"%.tgz$",
	"%.tbz2$",
	"%.txz$",
	"%.zst$",
	"%.lz4$",
	"%.jar$",
	"%.war$",
}

local function is_archive(file_path)
	for _, ext in ipairs(archive_extensions) do
		if file_path:match(ext) then
			return true
		end
	end
	return false
end

-- 检查是否需要密码（使用 timeout 避免卡死）
local function check_needs_password(file_path)
	-- 使用 -- 作为参数分隔符，并使用 echo 提供空输入
	local cmd = string.format('echo "" | 7z l "%s" 2>&1', file_path)
	local handle = io.popen(cmd)
	local result = handle:read("*a")
	handle:close()

	-- 检查是否需要密码
	if result:find("Can't open encrypted") or result:find("Password required") or result:find("Enter password") then
		return true
	end
	return false
end

-- 解压单个文件
local function extract_archive(file, dest, password)
	local cmd
	if password and password ~= "" then
		-- 使用 echo 传递密码，避免 7z 等待输入
		cmd = string.format('echo "%s" | 7z x -y -p"%s" -o"%s" "%s" 2>&1', password, password, dest, file)
	else
		-- 没有密码时也使用 echo 提供空输入，避免卡死
		cmd = string.format('echo "" | 7z x -y -o"%s" "%s" 2>&1', dest, file)
	end

	local handle = io.popen(cmd)
	local result = handle:read("*a")
	local success = handle:close()

	-- 检查密码错误
	if result:find("Wrong password") then
		return false, "wrong_password"
	end

	-- 检查是否成功
	if success == true or result:find("Everything is Ok") or result:find("0 errors") or result:find("100%%") then
		return true, nil
	end

	-- 其他错误
	return false, result
end

function M:entry(job)
	local all_files = get_selected_archives()

	if #all_files == 0 then
		ya.notify({
			title = "Error",
			content = "No file selected.",
			timeout = 3,
			level = "error",
		})
		return
	end

	local archives = {}
	for _, file in ipairs(all_files) do
		if is_archive(file) then
			table.insert(archives, file)
		end
	end

	if #archives == 0 then
		ya.notify({
			title = "Error",
			content = "No archive files selected",
			timeout = 3,
			level = "error",
		})
		return
	end

	-- 显示找到的文件
	local file_list = ""
	for i, file in ipairs(archives) do
		local name = file:match("[/\\]([^/\\]+)$") or file
		file_list = file_list .. name
		if i < #archives and i < 3 then
			file_list = file_list .. ", "
		end
	end
	if #archives > 3 then
		file_list = file_list .. " and " .. (#archives - 3) .. " more"
	end

	ya.notify({
		title = "7z Extract",
		content = string.format("Processing %d file(s): %s", #archives, file_list),
		timeout = 2,
		level = "info",
	})

	-- 获取目标目录
	local current_dir = "."
	if archives[1] then
		local dir = archives[1]:match("^(.+)[/\\][^/\\]+$")
		if dir then
			current_dir = dir
		end
	end

	local dest, event = ya.input({
		title = "Extract to:",
		value = current_dir,
		placeholder = "Target directory",
		pos = { "top-center", y = 3, w = 60 },
	})

	if event ~= 1 then
		return
	end

	if not dest or dest == "" then
		dest = current_dir
	end

	dest = dest:gsub("\\", "/")
	if not dest:match("/$") then
		dest = dest .. "/"
	end

	-- 创建目标目录
	local mkdir_cmd
	if package.config:sub(1, 1) == "\\" then
		mkdir_cmd = string.format('if not exist "%s" mkdir "%s"', dest, dest)
	else
		mkdir_cmd = string.format('mkdir -p "%s"', dest)
	end
	os.execute(mkdir_cmd)

	-- 预先检查哪些文件需要密码
	local need_pass_files = {}
	local no_pass_files = {}

	for _, file in ipairs(archives) do
		if check_needs_password(file) then
			table.insert(need_pass_files, file)
		else
			table.insert(no_pass_files, file)
		end
	end

	-- 如果需要密码的文件存在，询问密码
	local global_password = nil
	if #need_pass_files > 0 then
		local pass_list = ""
		for i, file in ipairs(need_pass_files) do
			local name = file:match("[/\\]([^/\\]+)$") or file
			pass_list = pass_list .. name
			if i < #need_pass_files and i < 3 then
				pass_list = pass_list .. ", "
			end
		end
		if #need_pass_files > 3 then
			pass_list = pass_list .. " and " .. (#need_pass_files - 3) .. " more"
		end

		local input_pass, pass_event = ya.input({
			title = string.format("Password Required (%d file(s))", #need_pass_files),
			value = "",
			placeholder = string.format("Enter password for: %s", pass_list),
			pos = { "top-center", y = 3, w = 60 },
		})

		if pass_event ~= 1 then
			ya.notify({
				title = "Cancelled",
				content = "Extraction cancelled",
				timeout = 1,
				level = "info",
			})
			return
		end

		global_password = input_pass or ""
	end

	-- 解压所有文件
	local success_count = 0
	local fail_count = 0
	local failed_files = {}
	local password_wrong_files = {}

	-- 先解压不需要密码的文件
	local all_to_extract = {}
	for _, file in ipairs(no_pass_files) do
		table.insert(all_to_extract, { file = file, need_pass = false })
	end
	for _, file in ipairs(need_pass_files) do
		table.insert(all_to_extract, { file = file, need_pass = true })
	end

	for i, item in ipairs(all_to_extract) do
		local file = item.file
		local filename = file:match("[/\\]([^/\\]+)$") or file

		-- 显示进度
		if #all_to_extract > 1 then
			ya.notify({
				title = "Extracting",
				content = string.format("Progress: %d/%d - %s", i, #all_to_extract, filename),
				timeout = 1,
				level = "info",
			})
		end

		local success, err
		if item.need_pass then
			success, err = extract_archive(file, dest, global_password)
		else
			success, err = extract_archive(file, dest, nil)
		end

		if success then
			success_count = success_count + 1
		else
			fail_count = fail_count + 1
			if err == "wrong_password" then
				table.insert(password_wrong_files, filename)
			else
				table.insert(failed_files, filename)
			end
		end
	end

	-- 显示结果
	if success_count > 0 or fail_count > 0 then
		local message_lines = {}
		if success_count > 0 then
			table.insert(message_lines, string.format("✓ Extracted: %d/%d files", success_count, #archives))
		end
		if #failed_files > 0 then
			table.insert(message_lines, string.format("✗ Failed: %s", table.concat(failed_files, ", ")))
		end
		if #password_wrong_files > 0 then
			table.insert(
				message_lines,
				string.format("🔒 Wrong password: %s", table.concat(password_wrong_files, ", "))
			)
		end

		local title = "Complete"
		local level = "info"
		if fail_count == #archives then
			title = "Extraction Failed"
			level = "error"
		elseif fail_count > 0 then
			title = "Partial Success"
			level = "warning"
		end

		ya.notify({
			title = title,
			content = table.concat(message_lines, "\n"),
			timeout = 5,
			level = level,
		})
	end

	ya.emit("refresh", {})
end

return M
