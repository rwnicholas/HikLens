package io.github.rwnicholas.hiklens

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import io.github.rwnicholas.hiklens.ui.HikLensApp
import io.github.rwnicholas.hiklens.ui.HikLensViewModel
import io.github.rwnicholas.hiklens.ui.theme.HikLensTheme

class MainActivity : ComponentActivity() {
    private val viewModel: HikLensViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
        )
        setContent {
            HikLensTheme {
                HikLensApp(viewModel = viewModel)
            }
        }
    }
}
