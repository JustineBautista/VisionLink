# ML Kit text recognition references optional script recognizers (Chinese,
# Japanese, Korean, Devanagari) that this app doesn't include. Ignore them.
-dontwarn com.google.mlkit.vision.text.chinese.**
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**

# MediaPipe (hand tracking for sign language) bundles AutoValue, which refers
# to compile-time-only javax.lang.model classes. They are never used at run time.
-dontwarn javax.lang.model.**
-dontwarn autovalue.shaded.**
# MediaPipe's native code looks up its Java classes and protobufs by name.
-keep class com.google.mediapipe.** { *; }
-keep class com.google.protobuf.** { *; }
# Profiling/template protos that MediaPipe's tasks build leaves out.
-dontwarn com.google.mediapipe.proto.**
