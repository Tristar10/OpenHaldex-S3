package com.openhaldex.app

import android.Manifest
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Build
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.List
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Snackbar
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.openhaldex.app.ble.blePermissions
import com.openhaldex.app.ui.EngineScreen
import com.openhaldex.app.ui.HomeScreen
import com.openhaldex.app.ui.LoggerScreen
import com.openhaldex.app.ui.OpenHaldexTheme
import com.openhaldex.app.ui.Palette
import com.openhaldex.app.ui.WifiScreen

class MainActivity : ComponentActivity() {
    private val model get() = (application as OpenHaldexApp).model

    private val permissionLauncher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        model.startLinks()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val wanted = blePermissions().toMutableList()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) wanted += Manifest.permission.POST_NOTIFICATIONS
        permissionLauncher.launch(wanted.toTypedArray())
        setContent { OpenHaldexTheme { Root(model) } }
    }

    override fun onResume() {
        super.onResume()
        model.startLinks()  // Picks up permissions granted in Settings, Bluetooth turned on, etc.
    }
}

private data class Tab(val title: String, val icon: ImageVector)

private val tabs = listOf(
    Tab("Home", Icons.Filled.Home),
    Tab("Engine", Icons.Filled.Build),
    Tab("Wi-Fi", Icons.Filled.Settings),
    Tab("Logger", Icons.Filled.List),
)

@Composable
private fun Root(model: AppModel) {
    var tab by rememberSaveable { mutableIntStateOf(0) }
    val toast by model.toast.collectAsStateWithLifecycle()
    Scaffold(
        containerColor = Palette.navy,
        bottomBar = {
            NavigationBar(containerColor = Palette.navyHigh) {
                tabs.forEachIndexed { i, t ->
                    NavigationBarItem(
                        selected = tab == i,
                        onClick = { tab = i },
                        icon = { Icon(t.icon, contentDescription = t.title) },
                        label = { Text(t.title) },
                        colors = NavigationBarItemDefaults.colors(
                            selectedIconColor = Palette.cyan,
                            selectedTextColor = Palette.cyan,
                            indicatorColor = Palette.blue.copy(alpha = 0.35f),
                            unselectedIconColor = Palette.secondary,
                            unselectedTextColor = Palette.secondary,
                        ),
                    )
                }
            }
        },
    ) { pad ->
        Box(Modifier.fillMaxSize().padding(pad)) {
            when (tab) {
                0 -> HomeScreen(model)
                1 -> EngineScreen(model)
                2 -> WifiScreen(model)
                else -> LoggerScreen(model)
            }
            toast?.let {
                Snackbar(
                    Modifier.align(Alignment.BottomCenter).padding(12.dp),
                    containerColor = Palette.navyHigh, contentColor = Color.White,
                ) { Text(it) }
            }
        }
    }
}
