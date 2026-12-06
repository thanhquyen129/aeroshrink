package com.tbapp.aeroshrink.share

import android.app.Activity
import android.content.ClipData
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.Toast
import com.tbapp.aeroshrink.locale.AppLocaleContextWrapper
import androidx.core.content.FileProvider
import com.tbapp.aeroshrink.R
import com.tbapp.aeroshrink.engine.common.AeroShrinkEngineContainer
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.util.UUID

/**
 * Transparent share entry point — never bootstraps Flutter.
 */
class ShareCompressActivity : Activity(), ShareBottomSheetController.Listener {

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(AppLocaleContextWrapper.wrap(newBase))
    }

    private val activityScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var sheetController: ShareBottomSheetController? = null
    private var pipelineJob: Job? = null
    private var cancelled = false
    private lateinit var sessionId: String
    private var incomingUris: List<Uri> = emptyList()
    private var stagedItems: List<StagedShareItem> = emptyList()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val container = AeroShrinkEngineContainer.getInstance(applicationContext)
        ShareTempSweeper.sweep(applicationContext.cacheDir, container.storageGuard)

        sessionId = savedInstanceState?.getString(STATE_SESSION_ID)
            ?: UUID.randomUUID().toString().replace("-", "")
        ShareTempSweeper.registerActiveSession(sessionId)

        incomingUris = extractIncomingUris(intent)
        if (incomingUris.isEmpty()) {
            showFatalAndFinish(getString(R.string.share_error_no_content))
            return
        }

        val stageResult = ShareUriStager(applicationContext, container.storageGuard, cacheDir)
            .stageUris(sessionId, incomingUris)
        when (stageResult) {
            is ShareStageResult.Error -> {
                showFatalAndFinish(stageResult.message)
                return
            }
            is ShareStageResult.Success -> stagedItems = stageResult.items
        }

        sheetController = ShareBottomSheetController(this, this).also { it.show() }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString(STATE_SESSION_ID, sessionId)
    }

    override fun onDestroy() {
        pipelineJob?.cancel()
        activityScope.cancel()
        sheetController?.dismiss()
        ShareTempSweeper.unregisterActiveSession(sessionId)
        super.onDestroy()
    }

    override fun onShareRequested(
        preset: SharePreset,
        stripGps: Boolean,
        customTargetBytes: Long?,
    ) {
        if (stagedItems.isEmpty()) {
            showFatalAndFinish(getString(R.string.share_error_no_content))
            return
        }
        cancelled = false
        sheetController?.setProcessing(true)
        sheetController?.updateProgress(0.0)

        pipelineJob?.cancel()
        pipelineJob = activityScope.launch {
            try {
                val result = SharePipeline(applicationContext).compressStaged(
                    sessionId = sessionId,
                    stagedItems = stagedItems,
                    preset = preset,
                    stripPrivacyMetadata = stripGps,
                    customTargetBytes = customTargetBytes,
                    isCancelled = { cancelled },
                    onProgress = { fraction ->
                        sheetController?.updateProgress(fraction)
                    },
                )
                when (result) {
                    is SharePipelineResult.Cancelled -> {
                        SharePipeline(applicationContext).cleanupSessionDirs(sessionId)
                        finish()
                    }
                    is SharePipelineResult.Error -> {
                        sheetController?.showError(result.message)
                    }
                    is SharePipelineResult.Success -> launchChooser(result.outputs)
                }
            } catch (ce: CancellationException) {
                SharePipeline(applicationContext).cleanupSessionDirs(sessionId)
                finish()
            } catch (_: Throwable) {
                sheetController?.showError(getString(R.string.share_error_generic))
            }
        }
    }

    override fun onCancelRequested() {
        cancelled = true
        pipelineJob?.cancel()
        SharePipeline(applicationContext).cleanupSessionDirs(sessionId)
        finish()
    }

    private fun launchChooser(outputs: List<ShareOutputItem>) {
        if (outputs.isEmpty()) {
            sheetController?.showError(getString(R.string.share_error_no_output))
            return
        }
        val authority = "${applicationContext.packageName}.sharefileprovider"
        val exclude = arrayOf(ComponentName(this, ShareCompressActivity::class.java))
        val uris = outputs.map { item ->
            FileProvider.getUriForFile(this, authority, item.file)
        }

        val sendIntent = if (uris.size == 1) {
            Intent(Intent.ACTION_SEND).apply {
                type = outputs.first().mimeType
                putExtra(Intent.EXTRA_STREAM, uris.first())
            }
        } else {
            Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                type = "image/*"
                putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
            }
        }
        sendIntent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        sendIntent.putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS, exclude)
        sendIntent.clipData = ClipData.newUri(contentResolver, "share", uris.first()).apply {
            for (index in 1 until uris.size) {
                addItem(ClipData.Item(uris[index]))
            }
        }

        val chooser = Intent.createChooser(sendIntent, getString(R.string.share_chooser_title))
        chooser.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        chooser.putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS, exclude)

        sheetController?.dismiss()
        startActivity(chooser)
        finish()
    }

    private fun extractIncomingUris(intent: Intent?): List<Uri> {
        if (intent == null) return emptyList()
        val action = intent.action ?: return emptyList()
        return when (action) {
            Intent.ACTION_SEND -> {
                val stream = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                if (stream != null) listOf(stream) else emptyList()
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.toList().orEmpty()
            }
            else -> emptyList()
        }
    }

    private fun showFatalAndFinish(message: String) {
        Toast.makeText(this, message, Toast.LENGTH_LONG).show()
        SharePipeline(applicationContext).cleanupSessionDirs(sessionId)
        finish()
    }

    companion object {
        private const val STATE_SESSION_ID = "share_session_id"
    }
}