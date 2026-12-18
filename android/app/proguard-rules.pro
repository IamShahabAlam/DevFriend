# DevFriend release shrinking rules.

# OCR (Dev Toolkit) bundles only the Latin-script recognizer. google_mlkit_text_recognition references the optional
# Chinese, Devanagari, Japanese and Korean recognizers, which are not on the classpath; DevFriend never selects them.
-dontwarn com.google.mlkit.vision.text.chinese.**
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**

# hev-socks5-tunnel registers its JNI natives on this class by name (JNI_OnLoad -> FindClass/RegisterNatives).
# HevTunnel is also annotated @Keep; this rule documents the requirement next to the other native bindings.
-keep class com.devcatstudios.devfriend.network.HevTunnel { *; }
