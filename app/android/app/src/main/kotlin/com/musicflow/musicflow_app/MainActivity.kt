package com.musicflow.musicflow_app

import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// Extends AudioServiceActivity, not FlutterActivity.
///
/// audio_service drives a MediaSession that must be attached to an activity it
/// controls; a plain FlutterActivity leaves it without an engine and the
/// session fails to start, so no metadata ever reaches a car head unit.
class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // The bundled Go engine ships as libmusicflow_engine.so so it can live
        // in nativeLibraryDir, the one place Android permits exec().
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "musicflow/native")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "nativeLibraryDir" -> result.success(applicationInfo.nativeLibraryDir)
                    else -> result.notImplemented()
                }
            }
    }
}
