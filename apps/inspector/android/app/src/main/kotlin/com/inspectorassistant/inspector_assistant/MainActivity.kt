package com.inspectorassistant.inspector_assistant

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var updateBridge: UpdateChannelBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        updateBridge = UpdateChannelBridge(this, flutterEngine).also { it.register() }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        updateBridge?.dispose()
        updateBridge = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
