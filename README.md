# ttt-java-runner

给 [ttt](https://github.com/eugenioenko/ttt) 用的 Java 插件：**运行**和**调试** Java 程序，
顺手带一个语言服务器卡死时的修复按钮。

在 VS Code 里点 Run 不用跑 Maven——语言服务器把 classpath 算好，扩展直接起 JVM。
这个插件就是把这件事搬到 ttt 里，外加一个断点调试。

## 能做什么

**运行**（命令面板搜 `Java Runner`）

- **Run Current File**：向 JDT LS 要 classpath，直接 `java -cp` 启动。不走 Maven，改完保存就能跑
- **Run Current File (Maven exec)**：兜底，`mvn install && mvn exec:java`，适合项目还没被语言服务器导入时
- **Run Tests for Current File**：`mvn test -Dtest=<类名>`
- **Build Module**：`mvn -pl <模块> -am -DskipTests install`

**调试**（F5）

插件装好之后 ttt 的调试器里就有了 `java` 类型。在 `.ttt/launch.json` 里配上
`mainClass` 就能打断点调试，支持常用的 DAP 操作：断点、单步、调用栈、变量、
Watch、Evaluate、暂停/继续。

```json
{
  "version": "0.2.0",
  "configurations": [
    {
      "name": "Debug MyApp",
      "type": "java",
      "request": "launch",
      "mainClass": "com.example.app.Main",
      "cwd": "${workspaceFolder}"
    }
  ]
}
```

`projectName` 可以不写，会自动从 classpath 里找包含这个主类的模块。
调试不走 `mvn`，而是用 `java-debug` 在 JDT LS 里面起一个 DAP 会话——
和 VS Code 的 Java 调试是同一套东西。

**语言服务器**

装了插件就不用另外配 LSP 了：`on_install` 会往 `settings.json` 写
`lsp.servers.java`（走 `ttt-java lsp`），提供补全、跳转、诊断、Outline、引用。

**卡死了怎么办**

右下角有个状态：`Java ✓` 正常，`Java ⚠` 有问题。点它弹确认框，确认后
把卡住的守护进程清掉、重新拉起语言服务器。命令面板里也有：

- **修复语言服务器** — 清状态重启，几秒钟
- **完全重置 Java 环境** — 连 JDT 索引一起删，下次重新导入 Maven（10–40 秒）
- **查看 Java 环境状态** — 把体检结果打出来，方便贴给维护者

Run 不会偷偷自动修复：语言服务器坏了就报错并把原因打出来，问题你说了算。

## 怎么装

```bash
git clone https://github.com/weicy98/ttt-java-runner.git
cd ttt-java-runner
./install.sh
```

脚本把插件放到 `~/.config/ttt/plugins/run-java`，并往 `settings.json` 里写好
Java 的 LSP 和调试器配置（已有的不会被覆盖）。

也可以直接在 ttt 里装：**Plugins: Install from URL**，填
`https://github.com/weicy98/ttt-java-runner`。`on_install` 同样会写默认配置。

装完重启 ttt，弹窗里点一次 Allow 批准权限。之后打开 `.java` 文件，
右下角出现 `Java ✓` 就准备好了。

> 不用插件系统也能用：`bin/ttt-java lsp`、`dap`、`run` 都是独立可执行的，
> 手动写进 `settings.json` 就行。

## 需要什么

| 组件 | 说明 |
|---|---|
| ttt | 带插件 API 1 的版本 |
| Python | 3.8+，`python3` 在 PATH |
| Eclipse JDT LS | `jdtls` 在 PATH，或在 `~/jdtls`、`/opt/jdtls`、`~/.local/share/jdtls` |
| JDK 21+ | 跑 JDT LS 用；项目本身用的 JDK 按 pom 的 `java.version` 自动找 |
| java-debug | 放在 `<jdtls>/java-debug/*.jar`，没有它只能运行不能断点 |
| Lombok（可选） | `~/.m2` 里有就自动挂上 |

工具链会按这个顺序找，**你在 ttt 里已经配过的 JDK / jdtls / java-debug 会直接复用**：

```
环境变量 → ttt 的 settings.json → PATH → 常见安装目录
```

具体读哪些字段：

| 找什么 | 来源 |
|---|---|
| `jdtls` | `TTT_JAVA_JDTLS` → `lsp.servers.java.command[0]` → `PATH` → 常见目录 |
| JDT LS 用的 JDK | `TTT_JAVA_EXECUTABLE` → `lsp.servers.java.settings.java.jdt.ls.java.home` → `JAVA_HOME` → `PATH` |
| Maven 用的 JDK | `java.configuration.runtimes[].path` → 扫描 `~/.jdks`、`~/.sdkman`、`/usr/lib/jvm` → 回退到较新的 |
| java-debug jar | `TTT_JAVA_DEBUG_JAR` → `lsp.servers.java.initializationOptions.bundles[]` → `<jdtls>/java-debug/*.jar` → VS Code 扩展目录 |
| Lombok jar | `TTT_JAVA_LOMBOK` → `~/.m2` 最新版 |

设置文件读 `$TTT_CONFIG_DIR/settings.json` 或 `~/.config/ttt/settings.json`，
可用 `TTT_JAVA_SETTINGS` 指定别的。

## 它在底下怎么跑

就一个守护进程，管着**唯一**一个 JDT LS，LSP 和 DAP 都走它。
一个工作区、一次 Maven 导入、一份堆内存。

```
ttt --LSP(stdio)--> [ttt-java lsp] --socket--> daemon --stdio--> jdtls
ttt --DAP(listen)--> [ttt-java dap] --socket--> daemon
                                  \--TCP--> java-debug DAP server (jdtls 里)
```

- 同一个工作区（项目根和它的 Maven 模块算一棵树）共用一个 daemon
- 同时开两个 ttt，第二个窗口会起自己的私有 daemon（独立 Eclipse 工作区，1–2G）
- 关掉 ttt 后 daemon 保留 60 秒，期间再打开直接复用
- jdtls 的生命周期跟着 daemon，不会被某个 ttt 窗口关掉就带走

## 命令行

```bash
ttt-java lsp                       # LSP（settings 里用）
ttt-java dap                       # DAP（settings 里用）
ttt-java run <FQCN> [project]      # 用 JDT classpath 直接跑
ttt-java jdk [major]               # 找一个 JDK 的 JAVA_HOME
ttt-java preflight                 # 体检：exit 1 说明 daemon 坏了
ttt-java recover [--hard]          # 清状态重启（--hard 连 JDT 索引一起清）
ttt-java setup [--settings FILE]   # 写 lsp/debug 配置
ttt-java guess <File.java>         # 从路径推出全限定类名
```

状态文件在 `~/.cache/ttt-java`，JDT 工作区在 `~/.cache/jdtls/workspace-ttt`。

## 环境变量

| 变量 | 默认 | 说明 |
|---|---|---|
| `TTT_JAVA_JDTLS` | 自动 | `jdtls` 启动脚本 |
| `TTT_JAVA_EXECUTABLE` | 自动 | 跑 JDT LS 的 java |
| `TTT_JAVA_LOMBOK` | `~/.m2` 最新 | Lombok agent |
| `TTT_JAVA_DEBUG_JAR` | 自动 | java-debug 插件 jar |
| `TTT_JAVA_STATE` | `~/.cache/ttt-java` | 端口/pid/日志 |
| `TTT_JAVA_JDTLS_DATA` | `~/.cache/jdtls` | Eclipse 工作区根 |
| `TTT_JAVA_IDLE_EXIT` | `60` | ttt 关闭后 daemon 保留秒数 |
| `TTT_JAVA_READY_TIMEOUT` | `300` | 等语言服务器就绪的上限（秒）；冷的 Maven 工程第一次会更久 |
| `TTT_JAVA_CLASSPATH_TIMEOUT` | `240` | 等 Maven 导入完成、能解析出 classpath 的上限（秒） |
| `TTT_JAVA_ROOT` | 自动 | 强制指定项目根 |
| `TTT_JAVA_SETTINGS` | ttt 的 settings.json | 读取工具链用 |

插件里也可以用设置 `run-java.tttJava` 指定 `ttt-java` 的路径
（默认先用 PATH 里的 `ttt-java`，找不到再用插件自带的 `bin/ttt-java`）。

## 出问题时

```bash
ttt-java preflight      # 状态文件过期没？daemon 还应答吗？
ttt-java recover        # 一键清干净
ttt-java recover --hard # 索引坏了再试这个
tail -f ~/.cache/ttt-java/ttt-java.log
tail -f ~/.cache/jdtls/workspace-ttt/.metadata/.log   # jdtls 自己的日志
```

或者在 ttt 里点右下角的 `Java ⚠`。

## 已知限制

- 一个工作区只服务一个语言客户端；同一工作区开第二个 ttt 会用私有 daemon
- 运行和调试都依赖 JDT LS 已导入完 Maven 项目；大项目刚打开时先等 `Java ✓`
- DAP 用 `listen` 模式，adapter 要先打印地址（本工具已处理）
- Windows 没测过，进程和路径处理是按 POSIX 写的

## License

MIT
