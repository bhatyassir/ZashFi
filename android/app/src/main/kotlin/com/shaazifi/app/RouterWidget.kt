package com.shaazifi.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetProvider

/**
 * Home-screen widget. Shows only what the app last saw (title and lines written by the Dart
 * WidgetStore through home_widget); it holds no secrets and never wakes the app.
 */
class RouterWidget : HomeWidgetProvider() {
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray, widgetData: SharedPreferences) {
        val open = PendingIntent.getActivity(
            context, 0,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        for (id in appWidgetIds) {
            val views = RemoteViews(context.packageName, R.layout.widget_router).apply {
                setTextViewText(R.id.widget_title, widgetData.getString("widget_title", null) ?: context.getString(R.string.app_name))
                setTextViewText(R.id.widget_body, widgetData.getString("widget_body", null) ?: context.getString(R.string.widget_empty))
                setOnClickPendingIntent(R.id.widget_root, open)
            }
            appWidgetManager.updateAppWidget(id, views)
        }
    }
}
