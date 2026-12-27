require 'xcodeproj'
p = Xcodeproj::Project.new('VoiceNative.xcodeproj')
app=p.new_target(:application,'VoiceNative',:ios,'16.0')
app.add_file_references([p.main_group.new_file('VoiceNative.swift')])
app.build_configurations.each do |config|
 config.build_settings.merge!({'PRODUCT_BUNDLE_IDENTIFIER'=>'cn.lab7.nativevoice.ios','INFOPLIST_FILE'=>'Info.plist','SWIFT_VERSION'=>'5.0','TARGETED_DEVICE_FAMILY'=>'1','CODE_SIGN_STYLE'=>'Automatic','PRODUCT_NAME'=>'VoiceNative'})
end
p.save
