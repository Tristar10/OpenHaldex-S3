package com.openhaldex.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** Colours from the car's livery (ios/OpenHaldex/Theme.swift). */
object Palette {
    val navy = Color(0xFF05091C)
    val navyHigh = Color(0xFF0B133B)
    val blue = Color(0xFF264DFF)
    val cyan = Color(0xFF66DBFF)
    val pink = Color(0xFFFF548F)
    val ice = Color(0xFFE0EDFF)
    val orange = Color(0xFFFFA23A)
    val card = Color(0.090f, 0.140f, 0.380f, 0.38f)
    val cardStroke = Color(0.400f, 0.560f, 1.000f, 0.22f)
    val idle = Color.White.copy(alpha = 0.07f)
    val secondary = Color.White.copy(alpha = 0.6f)
    val active = Brush.linearGradient(listOf(blue, Color(0.25f, 0.55f, 1.0f)))
    val lock = Brush.horizontalGradient(listOf(blue, cyan))
}

private val scheme = darkColorScheme(
    primary = Palette.cyan,
    onPrimary = Palette.navy,
    secondary = Palette.blue,
    tertiary = Palette.pink,
    background = Palette.navy,
    surface = Palette.navyHigh,
    onBackground = Color.White,
    onSurface = Color.White,
    surfaceVariant = Palette.navyHigh,
    error = Palette.pink,
)

@Composable
fun OpenHaldexTheme(content: @Composable () -> Unit) = MaterialTheme(colorScheme = scheme, content = content)

/** Navy with a soft blue glow from the top and a pink one bottom-right. */
fun Modifier.liveryBackground() = this
    .background(Palette.navy)
    .drawBehind {
        drawRect(
            Brush.radialGradient(
                listOf(Palette.blue.copy(alpha = 0.35f), Color.Transparent),
                center = Offset(size.width / 2, 0f), radius = 520.dp.toPx(),
            ),
        )
        drawRect(
            Brush.radialGradient(
                listOf(Palette.pink.copy(alpha = 0.10f), Color.Transparent),
                center = Offset(size.width, size.height), radius = 420.dp.toPx(),
            ),
        )
    }

@Composable
fun Screen(content: @Composable () -> Unit) {
    Box(Modifier.fillMaxSize().liveryBackground()) { content() }
}

/** Tracked caps with a cyan accent bar. */
@Composable
fun SectionTitle(title: String, modifier: Modifier = Modifier) {
    Row(modifier.padding(start = 4.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier.width(3.dp).height(12.dp).clip(RoundedCornerShape(2.dp))
                .background(Brush.verticalGradient(listOf(Palette.cyan, Palette.blue))),
        )
        Spacer(Modifier.width(7.dp))
        Text(
            title.uppercase(),
            style = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.6.sp),
            color = Palette.cyan.copy(alpha = 0.9f),
        )
    }
}

@Composable
fun ThemedCard(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(
        modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(Palette.card)
            .border(1.dp, Palette.cardStroke, RoundedCornerShape(16.dp)).padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
        content = content,
    )
}

@Composable
fun ValueRow(label: String, value: String, valueColor: Color = Palette.secondary) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = Color.White, fontSize = 15.sp)
        Spacer(Modifier.weight(1f))
        Text(value, color = valueColor, fontSize = 15.sp)
    }
}

@Composable
fun FlagRow(label: String, value: String, ok: Boolean) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = Color.White, fontSize = 15.sp)
        Spacer(Modifier.weight(1f))
        Dot(if (ok) Palette.cyan else Color.White.copy(alpha = 0.2f))
        Spacer(Modifier.width(6.dp))
        Text(value, color = Palette.secondary, fontSize = 15.sp)
    }
}

@Composable
fun Dot(color: Color, size: Int = 8) {
    Box(Modifier.size(size.dp).clip(CircleShape).background(color))
}

/** Big number over a tracked-caps label. */
@Composable
fun Stat(value: String, label: String, color: Color, modifier: Modifier = Modifier, big: Boolean = true) {
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
        Text(
            value, color = color, maxLines = 1,
            fontSize = if (big) 28.sp else 16.sp,
            fontWeight = if (big) FontWeight.Black else FontWeight.Bold,
        )
        Text(
            label, color = Palette.secondary, maxLines = 1,
            style = TextStyle(fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.sp),
        )
    }
}

@Composable
fun Pill(text: String, ok: Boolean, warn: Boolean = false) {
    Row(
        Modifier.clip(RoundedCornerShape(50)).background(Palette.idle).padding(horizontal = 10.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Dot(if (warn) Palette.pink else if (ok) Palette.cyan else Color.White.copy(alpha = 0.25f), 7)
        Spacer(Modifier.width(6.dp))
        Text(text, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
    }
}

const val DASH = "—"
