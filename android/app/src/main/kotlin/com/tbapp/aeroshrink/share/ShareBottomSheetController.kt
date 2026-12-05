package com.tbapp.aeroshrink.share

import android.app.Activity
import android.app.Dialog
import android.view.LayoutInflater
import android.view.View
import android.view.Window
import android.widget.Button
import android.widget.CheckBox
import android.widget.EditText
import android.widget.ProgressBar
import android.widget.TextView
import com.tbapp.aeroshrink.R

class ShareBottomSheetController(
    private val activity: Activity,
    private val listener: Listener,
) {
    interface Listener {
        fun onShareRequested(preset: SharePreset, stripGps: Boolean, customTargetBytes: Long?)
        fun onCancelRequested()
    }

    private var dialog: Dialog? = null
    private var selectedPreset: SharePreset = SharePreset.DEFAULT
    private var progressBar: ProgressBar? = null
    private var progressText: TextView? = null
    private var shareButton: Button? = null
    private var cancelButton: Button? = null
    private var stripGpsCheckBox: CheckBox? = null
    private var customTargetRow: View? = null
    private var customTargetInput: EditText? = null

    fun show() {
        dismiss()
        val sheetDialog = Dialog(activity)
        sheetDialog.requestWindowFeature(Window.FEATURE_NO_TITLE)
        val content = LayoutInflater.from(activity).inflate(R.layout.share_bottom_sheet, null)
        sheetDialog.setContentView(content)
        sheetDialog.setCancelable(true)
        sheetDialog.setCanceledOnTouchOutside(false)
        sheetDialog.window?.apply {
            setLayout(
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                android.view.ViewGroup.LayoutParams.WRAP_CONTENT,
            )
            setGravity(android.view.Gravity.BOTTOM)
            setBackgroundDrawableResource(android.R.color.transparent)
        }

        progressBar = content.findViewById(R.id.share_progress)
        progressText = content.findViewById(R.id.share_progress_text)
        shareButton = content.findViewById(R.id.share_action_share)
        cancelButton = content.findViewById(R.id.share_action_cancel)
        stripGpsCheckBox = content.findViewById(R.id.share_strip_gps_checkbox)
        stripGpsCheckBox?.isChecked = true
        customTargetRow = content.findViewById(R.id.share_custom_target_row)
        customTargetInput = content.findViewById(R.id.share_custom_target_kb)

        bindPresetButton(content, R.id.share_preset_zalo, SharePreset.ZaloHdSharp)
        bindPresetButton(content, R.id.share_preset_whatsapp, SharePreset.WhatsApp16Mb)
        bindPresetButton(content, R.id.share_preset_messenger, SharePreset.MessengerGmail25Mb)
        bindPresetButton(content, R.id.share_preset_gov100, SharePreset.GovForm100Kb)
        bindPresetButton(content, R.id.share_preset_gov200, SharePreset.GovForm200Kb)
        bindPresetButton(content, R.id.share_preset_custom, SharePreset.CustomTarget)

        shareButton?.setOnClickListener {
            val strip = stripGpsCheckBox?.isChecked == true
            val customBytes = if (selectedPreset == SharePreset.CustomTarget) {
                val kbText = customTargetInput?.text?.toString()?.trim().orEmpty()
                val kb = kbText.toLongOrNull()
                if (kb == null || kb <= 0L) {
                    showError(activity.getString(R.string.share_error_custom_target))
                    return@setOnClickListener
                }
                kb * 1024L
            } else {
                null
            }
            listener.onShareRequested(selectedPreset, strip, customBytes)
        }
        cancelButton?.setOnClickListener {
            listener.onCancelRequested()
        }
        sheetDialog.setOnCancelListener {
            listener.onCancelRequested()
        }

        selectPreset(content, SharePreset.DEFAULT)
        dialog = sheetDialog
        sheetDialog.show()
    }

    fun setProcessing(processing: Boolean) {
        shareButton?.isEnabled = !processing
        cancelButton?.isEnabled = !processing
        progressBar?.visibility = if (processing) View.VISIBLE else View.GONE
        progressText?.visibility = if (processing) View.VISIBLE else View.GONE
    }

    fun updateProgress(fraction: Double) {
        val percent = (fraction.coerceIn(0.0, 1.0) * 100.0).toInt()
        progressBar?.progress = percent
        progressText?.text = activity.getString(R.string.share_progress_format, percent)
    }

    fun showError(message: String) {
        progressText?.visibility = View.VISIBLE
        progressText?.text = message
        setProcessing(false)
    }

    fun dismiss() {
        dialog?.dismiss()
        dialog = null
    }

    private fun bindPresetButton(root: View, viewId: Int, preset: SharePreset) {
        root.findViewById<Button>(viewId)?.setOnClickListener {
            selectPreset(root, preset)
        }
    }

    private fun selectPreset(root: View, preset: SharePreset) {
        selectedPreset = preset
        val buttons = listOf(
            R.id.share_preset_zalo,
            R.id.share_preset_whatsapp,
            R.id.share_preset_messenger,
            R.id.share_preset_gov100,
            R.id.share_preset_gov200,
            R.id.share_preset_custom,
        )
        for (id in buttons) {
            root.findViewById<Button>(id)?.isSelected = false
        }
        val selectedId = when (preset) {
            SharePreset.ZaloHdSharp -> R.id.share_preset_zalo
            SharePreset.WhatsApp16Mb -> R.id.share_preset_whatsapp
            SharePreset.MessengerGmail25Mb -> R.id.share_preset_messenger
            SharePreset.GovForm100Kb -> R.id.share_preset_gov100
            SharePreset.GovForm200Kb -> R.id.share_preset_gov200
            SharePreset.CustomTarget -> R.id.share_preset_custom
        }
        root.findViewById<Button>(selectedId)?.isSelected = true
        customTargetRow?.visibility =
            if (preset == SharePreset.CustomTarget) View.VISIBLE else View.GONE
    }
}
