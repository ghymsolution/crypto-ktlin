from pathlib import Path

m = Path('android/app/src/main/AndroidManifest.xml')
s = m.read_text()
perms = ''.join(f'    <uses-permission android:name="android.permission.{p}"/>\n' for p in [
    'INTERNET', 'FOREGROUND_SERVICE', 'FOREGROUND_SERVICE_SPECIAL_USE',
    'POST_NOTIFICATIONS', 'WAKE_LOCK', 'REQUEST_IGNORE_BATTERY_OPTIMIZATIONS'])
s = s.replace('<application', perms + '    <application', 1)
service = '''    <service android:name="com.pravera.flutter_foreground_task.service.ForegroundService"
            android:foregroundServiceType="specialUse" android:exported="false">
            <property android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE" android:value="market price alerts"/>
        </service>
    </application>'''
m.write_text(s.replace('</application>', service))

with open('android/app/build.gradle.kts', 'a') as f:
    f.write('''
android { compileOptions { isCoreLibraryDesugaringEnabled = true } }
dependencies { coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4") }
''')
