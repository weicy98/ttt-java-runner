-- run-java: "Run" commands for Maven Java projects.
--
-- Primary path mirrors VS Code: ask the running JDT LS for the project's
-- classpath, then start the JVM with `java -cp` (that is what `ttt-java run`
-- does). No `mvn install`, no exec-maven-plugin, no extra Maven launch.
--
-- Fallback path uses Maven (exec:java) for projects the language server has
-- not imported yet, or when the ttt-java daemon is unavailable.
local ttt = require("ttt")
local editor = require("ttt.editor")
local fs = require("ttt.fs")
local sys = require("ttt.system")
local term = require("ttt.terminal")

local EXEC_PLUGIN = "org.codehaus.mojo:exec-maven-plugin:3.6.3:java"

-- ttt-java owns the single JDT LS instance (lsp + debug + run). It is looked up
-- in this order, so the plugin works without editing paths after installing:
--   1. setting run-java.tttJava (absolute path or a name on PATH)
--   2. "ttt-java" from PATH
--   3. <plugin dir>/bin/ttt-java shipped with the plugin
local settings = require("ttt.settings")

local DEFAULT_BIN = "ttt-java"
local PLUGIN_DIR = ttt.plugin_dir and ttt.plugin_dir() or ""

local function configured_bin()
  local value = settings.get("run-java.tttJava")
  if type(value) == "string" and value ~= "" then return value end
  return nil
end

local function shipped_bin()
  if PLUGIN_DIR == "" then return nil end
  return PLUGIN_DIR .. "/bin/ttt-java"
end

local TTT_JAVA = configured_bin() or DEFAULT_BIN
local TTT_JAVA_BIN = TTT_JAVA

-- absolute path used for terminal commands; resolved lazily below
local function resolve_bin_path()
  local configured = configured_bin()
  if configured and configured:find("/", 1, true) then
    return configured
  end
  local shipped = shipped_bin()
  if shipped and fs.exists(shipped) then
    return shipped
  end
  return configured or DEFAULT_BIN
end

local TTT_JAVA_PATH = resolve_bin_path()

local STATUS_ID = "java-health"
local healthy = true

local function run_ttt_java(args, timeout_ms)
  local opts = { timeout_ms = timeout_ms or 20000 }
  local ok, res = pcall(sys.exec, TTT_JAVA_BIN, args, opts)
  if not ok or type(res) ~= "table" then
    -- fall back to the absolute path (needs a per-path grant via sys.request_exec)
    ok, res = pcall(sys.exec, TTT_JAVA, args, opts)
  end
  if not ok or type(res) ~= "table" then
    return false, "cannot execute " .. TTT_JAVA_BIN .. ": " .. tostring(res), false
  end
  return res.exit_code == 0, (res.stdout or "") .. (res.stderr or ""), true
end

local function lsp_restart()
  if not ttt.exec_command("lsp.restartServer") then
    ttt.log("warn", "run-java: lsp.restartServer unavailable")
  end
end

-- Kill the daemons and clear state, then let ttt start a fresh language server.
local function repair(hard)
  local args = { "recover" }
  if hard then table.insert(args, "--hard") end
  local ok, out, available = run_ttt_java(args, 30000)
  if not available then
    ttt.notify("Java: 需要授予插件 system.exec(ttt-java) 权限才能自动修复", "error")
    return false
  end
  ttt.log("info", "run-java: recover -> " .. tostring(ok) .. " " .. (out or ""))
  lsp_restart()
  if hard then
    ttt.notify("Java: 已重置并重新导入 Maven，首次索引需要 10-40 秒", "warn")
  else
    ttt.notify("Java: 语言服务器已重启", "info")
  end
  return ok
end

local function refresh_status()
  local ok, out, available = run_ttt_java({ "preflight" }, 8000)
  healthy = ok
  local text = "Java"
  if available then
    text = ok and "Java ✓" or "Java ⚠"
  end
  ttt.set_status_item("right", STATUS_ID, text, {
    priority = 1200,
    on_click = function()
      if not available then
        ttt.show_info("Java 环境状态", {
          { key = "状态", value = "无法执行 ttt-java，请在插件权限里允许 system.exec" },
          { key = "详情", value = tostring(out) },
        })
        return
      end
      if healthy then
        ttt.confirm("Java 环境当前正常。仍然重启语言服务器？", function()
          repair(false)
        end)
      else
        ttt.confirm("Java 语言服务器异常，是否立即修复？（会重启语言服务器）", function()
          repair(false)
        end)
      end
      ttt.log("info", "run-java: preflight " .. (out or ""))
    end,
  })
end

local function dirname(path)
  return path:match("^(.*)/[^/]+$") or "/"
end

local function shq(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

-- Maven builds need a JDK matching the project's <java.version>. Instead of a
-- hardcoded table, ask ttt-java, which scans JAVA_HOME, ~/.jdks, ~/.sdkman,
-- /usr/lib/jvm and similar locations.
local jdk_cache = {}

local function ttt_java_home_for(major)
  local key = tostring(major or "default")
  if jdk_cache[key] ~= nil then return jdk_cache[key] or nil end
  local args = { "jdk" }
  if major then table.insert(args, tostring(major)) end
  local ok, out = run_ttt_java(args, 8000)
  local home = nil
  if ok and out then
    home = out:match("^%s*([^\r\n]+)")
  end
  jdk_cache[key] = home or false
  return home
end

local function read_java_version(pom_path)
  local pom = fs.read(pom_path)
  if not pom then return nil end
  local version = pom:match("<java%.version>%s*([%d%.]+)%s*</java%.version>")
    or pom:match("<maven%.compiler%.release>%s*([%d%.]+)%s*</maven%.compiler%.release>")
    or pom:match("<maven%.compiler%.source>%s*([%d%.]+)%s*</maven%.compiler%.source>")
  return version
end

local function major_of(version)
  if not version then return nil end
  if version:match("^1%.%d") then
    return version:match("^1%.(%d+)")
  end
  return version:match("^(%d+)")
end

-- Prefer the module's own pom, then fall back to the reactor root pom.
local function project_java_home(root_dir, module_dir)
  local version, source
  if module_dir and module_dir ~= root_dir then
    version = read_java_version(module_dir .. "/pom.xml")
    source = module_dir .. "/pom.xml"
  end
  if not version then
    version = read_java_version(root_dir .. "/pom.xml")
    source = root_dir .. "/pom.xml"
  end
  if not version then
    ttt.log("warn", "run-java: no <java.version>/maven.compiler.* in " .. tostring(source))
    return nil
  end
  ttt.log("info", "run-java: " .. tostring(source) .. " java version = " .. tostring(version))
  local major = major_of(version)
  local home = major and ttt_java_home_for(major)
  if home then
    return home, major
  end
  -- no exact JDK: a newer one can still compile with --release
  local fallback = ttt_java_home_for(nil)
  if fallback then
    ttt.log("info", "run-java: no JDK " .. tostring(major) ..
      ", falling back to " .. fallback)
    return fallback, major
  end
  return nil
end

local function jdk_prefix(root_dir, module_dir)
  local home = project_java_home(root_dir, module_dir)
  ttt.log("info", "run-java: JAVA_HOME for build = " .. tostring(home))
  if not home then return "" end
  return "export JAVA_HOME=" .. shq(home) .. '; export PATH="$JAVA_HOME/bin:$PATH"; '
end

-- Walk up from the active file collecting directories that hold a pom.xml.
-- The nearest one is the Maven module; the highest one is the reactor root.
local function locate_maven(file)
  local module_dir, root_dir = nil, nil
  local dir = dirname(file)
  while dir and dir ~= "" and dir ~= "/" do
    if fs.exists(dir .. "/pom.xml") then
      if not module_dir then module_dir = dir end
      root_dir = dir
    end
    local parent = dirname(dir)
    if parent == dir then break end
    dir = parent
  end
  return module_dir, root_dir
end

local function relative_path(root, path)
  if path == root then return "." end
  local prefix = root
  if prefix:sub(-1) ~= "/" then prefix = prefix .. "/" end
  if path:sub(1, #prefix) == prefix then
    return path:sub(#prefix + 1)
  end
  return path
end

local function module_flags(module_dir, root_dir)
  local rel = relative_path(root_dir, module_dir)
  if rel == "." then return "" end
  return "-pl " .. shq(rel) .. " -am "
end

local function single_module_flag(module_dir, root_dir)
  local rel = relative_path(root_dir, module_dir)
  if rel == "." then return "" end
  return "-pl " .. shq(rel) .. " "
end

local function spawn_and_run(root_dir, label, command, env)
  ttt.log("info", "run-java: " .. command)
  local spec = {
    shell = "",
    args = {},
    cwd = root_dir,
    label = label,
  }
  if env then spec.env = env end
  local id, err = term.spawn(spec)
  if not id then
    ttt.notify("Java Runner: cannot open terminal: " .. tostring(err), "error")
    return
  end
  term.focus(id)
  term.send(id, command .. "\n")
end

local function active_java_file()
  local file = editor.file_path()
  if not file or not file:match("%.java$") then
    ttt.notify("Java Runner: the active file is not a .java file", "warn")
    return nil
  end
  local module_dir, root_dir = locate_maven(file)
  if not module_dir then
    ttt.notify("Java Runner: no pom.xml found above this file", "warn")
    return nil
  end
  return file, module_dir, root_dir
end

-- Package name from the buffer, falling back to the path below src/main/java.
local function main_class_of(file, text)
  local class_name = editor.file_name():gsub("%.java$", "")
  local package = text and text:match("package%s+([%w_%.]+)%s*;")
  if package then
    return package .. "." .. class_name
  end
  local rel = file:match("/src/main/java/(.+)$") or file:match("/src/test/java/(.+)$")
  if rel then
    local dotted = rel:gsub("%.java$", ""):gsub("/", ".")
    return dotted
  end
  return class_name
end

local function has_main(text)
  return text and text:match("public%s+static%s+void%s+main%s*%(") ~= nil
end

-- Fast path: reuse the JDT LS classpath and start the JVM directly.
local function cmd_run_current()
  local file, module_dir, root_dir = active_java_file()
  if not file then return end

  local text = editor.buffer_text() or ""
  if not has_main(text) then
    ttt.notify("Java Runner: no public static void main(...) in this file", "warn")
    return
  end

  -- No silent self-heal here on purpose: if the language server is broken the
  -- user should SEE it and decide to repair, not have it fixed behind their
  -- back. The status bar item shows "Java ⚠" when preflight fails.

  local main_class = main_class_of(file, text)
  local command = shq(TTT_JAVA_PATH) .. " run " .. shq(main_class)
  spawn_and_run(root_dir, "run", command, { TTT_JAVA_ROOT = root_dir })
  ttt.notify("Java Runner: running " .. main_class .. " (JDT classpath)")
end

-- Fallback: build reactor deps and let Maven launch the JVM.
local function cmd_run_current_maven()
  local file, module_dir, root_dir = active_java_file()
  if not file then return end

  local text = editor.buffer_text() or ""
  if not has_main(text) then
    ttt.notify("Java Runner: no public static void main(...) in this file", "warn")
    return
  end

  local main_class = main_class_of(file, text)
  local command = jdk_prefix(root_dir, module_dir)
    .. "mvn " .. module_flags(module_dir, root_dir)
    .. "-DskipTests install && mvn " .. single_module_flag(module_dir, root_dir)
    .. EXEC_PLUGIN .. " -Dexec.mainClass=" .. shq(main_class)
    .. " -Dexec.cleanupDaemonThreads=false"
  spawn_and_run(root_dir, "run-mvn", command)
  ttt.notify("Java Runner: running " .. main_class .. " (Maven exec)")
end

local function cmd_run_test()
  local file, module_dir, root_dir = active_java_file()
  if not file then return end
  local class_name = editor.file_name():gsub("%.java$", "")
  local command = jdk_prefix(root_dir, module_dir)
    .. "mvn " .. module_flags(module_dir, root_dir)
    .. "test -Dtest=" .. shq(class_name) .. " -DfailIfNoTests=false"
  spawn_and_run(root_dir, "test", command)
  ttt.notify("Java Runner: testing " .. class_name)
end

local function cmd_build_module()
  local file, module_dir, root_dir = active_java_file()
  if not file then return end
  local rel = relative_path(root_dir, module_dir)
  local command = jdk_prefix(root_dir, module_dir)
    .. "mvn " .. module_flags(module_dir, root_dir) .. "-DskipTests install"
  spawn_and_run(root_dir, "build", command)
  ttt.notify("Java Runner: building " .. rel)
end

local function cmd_repair()
  ttt.confirm("重启 Java 语言服务器？正在运行的调试会话会断开。", function()
    repair(false)
  end)
end

local function cmd_hard_reset()
  ttt.confirm(
    "完全重置 Java 环境？会清空 JDT 索引，下次打开需要重新导入 Maven（10-40 秒）。",
    function()
      repair(true)
    end)
end

local function cmd_show_status()
  local ok, detail, available = run_ttt_java({ "preflight" }, 8000)
  local entries = {
    { key = "状态", value = (not available) and "无法执行 ttt-java（检查 system.exec 权限）"
        or (ok and "正常" or "异常（建议执行 Java: 修复语言服务器）") },
    { key = "ttt-java", value = TTT_JAVA_PATH },
    { key = "详情", value = (detail and detail ~= "") and detail:gsub("%s+$", "") or "(无输出)" },
  }
  ttt.show_info("Java 环境状态", entries)
end

-- Register the language server and debugger once, so a fresh install needs no
-- hand-edited settings.json. set_default keeps any value the user already has.
ttt.on_install(function()
  local home = ttt_java_home_for(nil)
  settings.set_default("lsp.servers.java", {
    command = { TTT_JAVA_PATH, "lsp" },
    languages = { [".java"] = "java" },
    rootMarkers = { ".git", ".mvn", "mvnw", "gradlew", "settings.gradle", "settings.gradle.kts", "pom.xml", "build.gradle", "build.gradle.kts" },
    initializationTimeout = 120000,
    settings = {
      java = {
        import = { maven = { enabled = true } },
        jdt = { ls = { java = { home = home or "" } } },
        references = { includeDecompiledSources = true },
      },
    },
  })
  settings.set_default("debug.adapters.java", {
    command = { TTT_JAVA_PATH, "dap" },
    transport = "listen",
    addressPattern = "^(127\\.0\\.0\\.1:\\d+)$",
    languages = { "java" },
    markers = { "pom.xml", "build.gradle", "build.gradle.kts" },
  })
end)

-- When the plugin ships its own copy of ttt-java, authorise that exact path once
-- (system.exec matches allowlist entries by file name; other copies need this).
if TTT_JAVA_PATH:find("/", 1, true) and sys.request_exec then
  ttt.set_timeout(500, function()
    sys.request_exec(TTT_JAVA_PATH, function(ok)
      ttt.log("info", "run-java: exec grant for " .. TTT_JAVA_PATH .. " = " .. tostring(ok))
    end)
  end)
end

-- The status item is the visible "recovery button": click it to repair.
ttt.set_timeout(300, function()
  refresh_status()
  ttt.set_interval(15000, refresh_status)
end)

ttt.register({
  commands = {
    { id = "runjava.runCurrent", title = "Run Current File", handler = cmd_run_current },
    { id = "runjava.runCurrentMaven", title = "Run Current File (Maven exec)", handler = cmd_run_current_maven },
    { id = "runjava.runTest", title = "Run Tests for Current File", handler = cmd_run_test },
    { id = "runjava.buildModule", title = "Build Module", handler = cmd_build_module },
    { id = "runjava.repair", title = "修复语言服务器 (Restart Java Server)", handler = cmd_repair },
    { id = "runjava.hardReset", title = "完全重置 Java 环境 (Re-import Maven)", handler = cmd_hard_reset },
    { id = "runjava.status", title = "查看 Java 环境状态", handler = cmd_show_status },
  },
})
