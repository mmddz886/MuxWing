# 构建产物约定

- 给用户交付的新应用和安装包统一放在项目根目录 `dist/`，使用固定文件名更新，不另建临时名称或带功能后缀的交付目录。
- macOS：`dist/MuxWing.app`、`dist/MuxWing-macOS.dmg`、`dist/MuxWing-macOS.zip`。完整构建使用 `bash build_macos.sh`。
- 仅构建 macOS 应用时，在 `flutter build macos --release` 成功后执行 `bash packaging/macos/package.sh --app-only`，把已验证的应用同步到固定位置。需要安装包时执行不带参数的打包脚本。
- Windows：`dist/MuxWing-Windows-x64-Setup.exe`、`dist/MuxWing-Windows-x64.zip`，使用 `build_windows.cmd`。不要单独交付缺少运行库的 EXE。
- `build/` 只用于构建中间文件和隔离预览。回复用户新包位置时链接 `dist/` 中本次实际生成的产物，并说明本次生成了哪些格式。
