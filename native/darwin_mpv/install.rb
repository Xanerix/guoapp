# Replace the complete linked mpv dependency set before CocoaPods embeds/signs it.
module GuoAppMpv
  def self.integrate(installer, platform)
    name = "media_kit_libs_#{platform == 'macos' ? 'macos' : 'ios'}_video"
    script = File.join(installer.sandbox.root, 'Target Support Files', name, "#{name}-xcframeworks.sh")
    raise "Missing CocoaPods mpv copy script: #{script}" unless File.file?(script)
    # Native outputs are outside CocoaPods' upstream XCFramework input list.
    # Always run this short copy phase so incremental builds cannot keep an old mpv.
    target = installer.pods_project.targets.find { |item| item.name == name }
    phase = target&.shell_script_build_phases&.find { |item| item.name == '[CP] Copy XCFrameworks' }
    raise "Missing CocoaPods mpv build phase: #{name}" unless phase
    phase.always_out_of_date = '1'
    installer.pods_project.save
    marker = '# GuoApp pinned Apple mpv dependency set'
    content = File.read(script).split(marker, 2).first
    # Remove the previous iOS-only executable replacement when upgrading a checkout.
    content = content.split('# GuoApp iOS pixel-buffer backend', 2).first
    File.write(script, content.rstrip + "\n" + marker + "\n" + <<~SH)
      guoapp_mpv_platform="#{platform}"
      if [[ "${PLATFORM_NAME}" == "iphonesimulator" ]]; then
        guoapp_mpv_platform="iossimulator"
      fi
      guoapp_mpv_arch="arm64"
      if [[ "${guoapp_mpv_platform}" != "ios" ]]; then
        guoapp_mpv_arch="universal"
      fi
      guoapp_mpv_root="${PODS_ROOT}/../../native/build/darwin-mpv/${guoapp_mpv_platform}-${guoapp_mpv_arch}/Frameworks"
      if [[ ! -d "${guoapp_mpv_root}/Mpv.framework" ]]; then
        echo "error: Missing mpv 0.42.0 dependencies. Run python3 native/darwin_mpv/build.py --platform ${guoapp_mpv_platform} --arch ${guoapp_mpv_arch}"
        exit 1
      fi
      for guoapp_mpv_framework in "${guoapp_mpv_root}"/*.framework; do
        guoapp_mpv_name="$(basename "${guoapp_mpv_framework}" .framework)"
        guoapp_mpv_target="${PODS_XCFRAMEWORKS_BUILD_DIR}/#{name}/${guoapp_mpv_name}.framework"
        if [[ ! -d "${guoapp_mpv_target}" ]]; then
          echo "error: No CocoaPods framework destination for ${guoapp_mpv_name}"
          exit 1
        fi
        cp "${guoapp_mpv_framework}/${guoapp_mpv_name}" "${guoapp_mpv_target}/${guoapp_mpv_name}"
      done
    SH
  end
end
