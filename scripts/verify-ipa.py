"""Check the packaged archives, not just pre-package build products."""
import plistlib, subprocess, tempfile, zipfile, pathlib, sys, re
release_source = (pathlib.Path(__file__).resolve().parent.parent / "HTMLAppV3/HTMLAppWhatsNewView.swift").read_text()
expected_version = re.search(r'static let compiledVersion = "([^"]+)"', release_source).group(1)
expected_build = re.search(r'static let compiledBuild = "([^"]+)"', release_source).group(1)
for archive in sys.argv[1:]:
    with tempfile.TemporaryDirectory() as tmp:
        with zipfile.ZipFile(archive) as z:
            assert z.testzip() is None
            z.extractall(tmp)
        app=pathlib.Path(tmp)/'Payload/HTMLApp.app'
        extension_points={'HTMLAppWidgets.appex':'com.apple.widgetkit-extension','HTMLAppKeyboard.appex':'com.apple.keyboard-service'}
        for bundle,expected in [(app,'com.mekabrine.htmlapp'),(app/'PlugIns/HTMLAppWidgets.appex','com.mekabrine.htmlapp.widgets'),(app/'PlugIns/HTMLAppKeyboard.appex','com.mekabrine.htmlapp.keyboard')]:
            info=plistlib.loads((bundle/'Info.plist').read_bytes())
            assert info['CFBundleIdentifier']==expected
            assert info['CFBundleShortVersionString']==expected_version, f"{bundle.name} version mismatch: {info.get('CFBundleShortVersionString')}"
            assert str(info['CFBundleVersion'])==expected_build, f"{bundle.name} build mismatch: {info.get('CFBundleVersion')}"
            # The app runs on iOS 15; the widget extension needs iOS 16 APIs.
            assert float(info['MinimumOSVersion'])<=(16.0 if bundle.suffix=='.appex' else 15.0), f"{bundle.name} MinimumOSVersion {info['MinimumOSVersion']}"
            assert set(info['UIDeviceFamily'])=={1,2}
            binary=bundle/info['CFBundleExecutable']
            assert binary.is_file()
            if bundle.suffix=='.appex': assert info['NSExtension']['NSExtensionPointIdentifier']==extension_points[bundle.name]
            if archive.endswith('HTMLApp.ipa') or 'TrollStore' in archive:
                ent=plistlib.loads(subprocess.check_output(['ldid','-e',str(binary)]))
                assert ent['com.apple.security.application-groups']==['group.com.mekabrine.htmlapp']
                print(archive,bundle.name,'embedded App Group verified')
            elif bundle.name=='HTMLAppKeyboard.appex':
                print(archive,bundle.name,'unsigned keyboard extension present')
            else:
                ent=plistlib.loads((bundle/'WidgetSigningRequirements.plist').read_bytes())
                assert ent['com.apple.security.application-groups']==['group.com.mekabrine.htmlapp']
                print(archive,bundle.name,'unsigned signing metadata verified; profile authorization NOT verified')
