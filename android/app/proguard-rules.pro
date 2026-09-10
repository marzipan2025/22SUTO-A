# ONNX Runtime 은 네이티브(C++) 쪽에서 JNI 로 자바 클래스를 이름으로 찾는다.
# R8 이 이름을 줄이면 FindClass 가 null 을 돌려주고, 첫 추론에서
#   "JNI DETECTED ERROR IN APPLICATION: java_class == null"
# 으로 앱이 통째로 죽는다. 릴리스 빌드에서만 나므로 더 늦게 발견된다.
# 그래서 이 묶음은 이름도 멤버도 손대지 않는다.
-keep class ai.onnxruntime.** { *; }
-keepclassmembers class ai.onnxruntime.** { *; }
-dontwarn ai.onnxruntime.**

# 네이티브에서 불러 쓰는 메서드는 어느 클래스에 있든 이름을 지킨다
-keepclasseswithmembernames class * {
    native <methods>;
}

# PdfBox-Android 는 JPEG2000 그림을 풀 때 별도 라이브러리(jp2-android)를 부른다.
# 우리는 글만 뽑으므로 그 라이브러리를 넣지 않았고, 그러면 R8 이 "없는 클래스"라며
# 빌드를 멈춘다. 그림을 안 볼 것이니 없어도 된다고 알려 준다.
-dontwarn com.gemalto.jp2.**
