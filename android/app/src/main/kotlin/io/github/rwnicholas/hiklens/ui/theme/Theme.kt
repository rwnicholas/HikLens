package io.github.rwnicholas.hiklens.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable

private val HikDarkColorScheme = darkColorScheme(
    primary = HikSky,
    onPrimary = HikBackground,
    secondary = HikBlue,
    onSecondary = HikTextPrimary,
    background = HikBackground,
    onBackground = HikTextPrimary,
    surface = HikSurface,
    onSurface = HikTextPrimary,
    surfaceVariant = HikSurfaceElevated,
    onSurfaceVariant = HikTextSecondary,
    outline = HikBorder,
    error = HikRed,
    onError = HikTextPrimary,
)

@Composable
fun HikLensTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = HikDarkColorScheme,
        typography = Typography,
        content = content,
    )
}
