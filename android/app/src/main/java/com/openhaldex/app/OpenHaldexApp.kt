package com.openhaldex.app

import android.app.Application

class OpenHaldexApp : Application() {
    lateinit var model: AppModel
        private set

    override fun onCreate() {
        super.onCreate()
        model = AppModel(this)
    }
}
