package com.inspectorassistant.inspector_assistant

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var updateBridge: UpdateChannelBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        updateBridge = UpdateChannelBridge(this, flutterEngine).also { it.register() }
    }

    @Deprecated("Activity result callback required by the Play flexible-update Activity API")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        updateBridge?.onUpdateActivityResult(requestCode, resultCode)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        updateBridge?.dispose()
        updateBridge = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
