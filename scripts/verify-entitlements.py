from pathlib import Path
import plistlib, subprocess, sys

root = Path(__file__).resolve().parent.parent
app = Path(sys.argv[1]) if len(sys.argv) > 1 else root/'dist/千里眼.app'
expected_app = {
    'com.apple.security.app-sandbox': True,
    'com.apple.security.files.bookmarks.app-scope': True,
    'com.apple.security.files.user-selected.read-only': True,
}
expected_worker = {'com.apple.security.app-sandbox': True, 'com.apple.security.inherit': True}
service = app/'Contents/XPCServices/ReleaseCheck.xpc'
expected_service = {'com.apple.security.app-sandbox': True, 'com.apple.security.network.client': True}
for binary, expected in [(app,expected_app),(app/'Contents/MacOS/ScanWorker',expected_worker),(service,expected_service)]:
    result = subprocess.run(['codesign','-d','--entitlements',':-',str(binary)],capture_output=True,check=True)
    actual = plistlib.loads(result.stdout)
    if actual != expected:
        raise SystemExit(f'不符合离线只读权限配置：{binary}: {actual}')
allowed = {
    'Contents/XPCServices/ReleaseCheck.xpc/Contents/Info.plist',
    'Contents/XPCServices/ReleaseCheck.xpc/Contents/MacOS/ReleaseCheck',
    'Contents/XPCServices/ReleaseCheck.xpc/Contents/_CodeSignature/CodeResources',
    'Contents/Info.plist', 'Contents/MacOS/QianLiYan', 'Contents/MacOS/ScanWorker',
    'Contents/Resources/QianLiYan.icns', 'Contents/_CodeSignature/CodeResources',
}
with (app/'Contents/Info.plist').open('rb') as plist:
    info = plistlib.load(plist)
with (service/'Contents/Info.plist').open('rb') as plist:
    component = plistlib.load(plist)
if component.get('CFBundleIdentifier') != info['CFBundleIdentifier'] + '.ReleaseCheck' or component.get('CFBundleExecutable') != 'ReleaseCheck':
    raise SystemExit('更新组件信息不匹配。')
if info.get('CFBundleIconFile') != 'QianLiYan.icns':
    raise SystemExit('应用包缺少兼容图标声明。')
if 'CFBundleIconName' in info:
    if info['CFBundleIconName'] != 'QianLiYan':
        raise SystemExit('应用包的分层图标名称不正确。')
    allowed.add('Contents/Resources/Assets.car')
trial = info['CFBundleIdentifier'] == 'local.qianliyan.search.transfer-preview.iRY6kt'
if trial:
    for lang in ('zh-CN', 'en'):
        name = f'USER_GUIDE.{lang}.html'
        relative = 'Contents/Resources/' + name
        allowed.add(relative)
        if len(sys.argv) > 2 and (app/relative).read_bytes() != (Path(sys.argv[2])/name).read_bytes():
            raise SystemExit(f'体验版指南与生成文件不一致：{name}')
elif len(sys.argv) > 2:
    raise SystemExit('体验版标识不匹配')
contents = list(app.rglob('*'))
actual_files = {p.relative_to(app).as_posix() for p in contents if p.is_file()}
allowed_directories = {str(parent) for item in allowed for parent in Path(item).parents if str(parent) != '.'}
actual_directories = {p.relative_to(app).as_posix() for p in contents if p.is_dir()}
if (actual_files != allowed or actual_directories != allowed_directories
        or any(p.is_symlink() or not (p.is_file() or p.is_dir()) for p in contents)):
    raise SystemExit(f'发布包目录不符合清单：额外 {actual_files - allowed}；缺失 {allowed - actual_files}')
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
print('PASS：发布清单和签名通过。搜索与扫描离线只读，独立更新组件仅有网络客户端权限。')
