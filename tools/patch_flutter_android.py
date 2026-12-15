"""يعدّل مشروع Flutter المولَّد (android) ليدعم: الإنترنت، التحديث الذاتي، الاسم."""
import glob, os, re, sys

root = sys.argv[1]
man_path = os.path.join(root, "android/app/src/main/AndroidManifest.xml")
s = open(man_path, encoding="utf-8").read()

perms = ('<uses-permission android:name="android.permission.INTERNET"/>\n'
         '    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES"/>\n'
         '    ')
s = s.replace("<application", perms + "<application", 1)
s = re.sub(r'android:label="[^"]*"', 'android:label="Phone Remote"', s, count=1)
s = s.replace("<application", '<application android:usesCleartextTraffic="true"', 1)
provider = ('<provider android:name="androidx.core.content.FileProvider" '
            'android:authorities="${applicationId}.fileprovider" android:exported="false" '
            'android:grantUriPermissions="true">'
            '<meta-data android:name="android.support.FILE_PROVIDER_PATHS" '
            'android:resource="@xml/pr_file_paths"/></provider>\n    ')
assert "</application>" in s
s = s.replace("</application>", provider + "</application>", 1)
open(man_path, "w", encoding="utf-8").write(s)

xml_dir = os.path.join(root, "android/app/src/main/res/xml")
os.makedirs(xml_dir, exist_ok=True)
with open(os.path.join(xml_dir, "pr_file_paths.xml"), "w", encoding="utf-8") as f:
    f.write('<?xml version="1.0" encoding="utf-8"?>\n<paths>\n'
            '    <cache-path name="updates" path="." />\n</paths>\n')

KT = '''package __PKG__

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pr/update")
            .setMethodCallHandler { call, result ->
                if (call.method != "install") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                if (path == null) {
                    result.error("no_path", "no path", null)
                    return@setMethodCallHandler
                }
                if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                    val i = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + packageName))
                    startActivity(i)
                    result.success("need_permission")
                    return@setMethodCallHandler
                }
                try {
                    val src = File(path)
                    val apk = File(cacheDir, "PhoneRemote-update.apk")
                    if (src.canonicalPath != apk.canonicalPath) {
                        src.copyTo(apk, overwrite = true)
                    }
                    val uri = FileProvider.getUriForFile(this, packageName + ".fileprovider", apk)
                    val i = Intent(Intent.ACTION_VIEW)
                    i.setDataAndType(uri, "application/vnd.android.package-archive")
                    i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(i)
                    result.success("started")
                } catch (e: Exception) {
                    result.error("install_failed", e.toString(), null)
                }
            }
    }
}
'''
matches = glob.glob(os.path.join(root, "android/app/src/main/**/MainActivity.kt"), recursive=True)
assert matches, "MainActivity.kt not found"
ma = matches[0]
pkg = re.search(r"^package\s+([\w.]+)", open(ma, encoding="utf-8").read(), re.M).group(1)
open(ma, "w", encoding="utf-8").write(KT.replace("__PKG__", pkg))
print("patched android project, package =", pkg)
