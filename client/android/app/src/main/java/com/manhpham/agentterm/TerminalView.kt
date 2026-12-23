package com.manhpham.agentterm

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PointF
import android.graphics.Rect
import android.graphics.Typeface
import android.text.InputType
import android.view.ActionMode
import android.view.GestureDetector
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.widget.OverScroller
import com.manhpham.agentterm.Core.Key
import kotlin.math.ceil
import kotlin.math.min
import kotlin.math.roundToInt

/** Draws the session on screen, and types into it. */
@SuppressLint("ViewConstructor")
class TerminalView(context: Context, private val heldKeys: HeldKeys) : View(context) {
    /** Control and Alt of the row of keys: they count for the next key only. */
    interface HeldKeys {
        fun take(): Int
    }

    private val density = resources.displayMetrics.density
    private var fontSize = Preferences.fontSize
    private val fonts = listOf(Typeface.NORMAL, Typeface.BOLD, Typeface.ITALIC, Typeface.BOLD_ITALIC)
        .map { Typeface.create(Typeface.MONOSPACE, it) }
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG)
    private var cellWidth = 1f
    private var cellHeight = 1f
    private var baseline = 0f

    private var cells: IntArray? = null
    private var clusters: List<String> = emptyList()
    private val run = StringBuilder()
    private var scrolled = 0f
    private var hadFocus = false

    /** How much smaller all of it is drawn, to fit. */
    private var scale = 1f
    private var isCursorLit = true
    private var isSelecting = false
    private var actions: ActionMode? = null
    private val touched = PointF()
    private val selectedFrom = PointF()
    private val flight = OverScroller(context)
    private var flown = 0
    private val blink = object : Runnable {
        override fun run() {
            isCursorLit = !isCursorLit
            invalidate()
            postDelayed(this, BLINK)
        }
    }

    init {
        isFocusable = true
        isFocusableInTouchMode = true
        setBackgroundColor(BACKGROUND)
        measureFont()
    }

    private fun measureFont() {
        paint.typeface = fonts[0]
        paint.textSize = fontSize * density
        cellWidth = paint.measureText("M")
        val metrics = paint.fontMetrics
        cellHeight = ceil(metrics.descent - metrics.ascent)
        baseline = -metrics.ascent
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        Core.onScreen = { read(false) }
        read(true)
        // A keyboard that is already up types here from now on.
        post { requestFocus() }
    }

    override fun onDetachedFromWindow() {
        Core.onScreen = null
        removeCallbacks(blink)
        actions?.finish()
        context.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(windowToken, 0)
        super.onDetachedFromWindow()
    }

    private fun read(whole: Boolean) {
        cells = Core.screen(whole) ?: return
        clusters = Core.clusters().split('\n')
        // Typing, and what else the core ends it for.
        if (actions != null && Core.selected() == null) actions?.finish()
        light()
    }

    /** The cursor is seen while something happens, and blinks after. */
    private fun light() {
        isCursorLit = true
        removeCallbacks(blink)
        if (isFocused && Preferences.blinks) postDelayed(blink, BLINK)
        invalidate()
    }

    override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
        // Android takes the focus from a view that has no room, as while the phone is turned.
        if (hadFocus && !isFocused) requestFocus()
        fit()
    }

    override fun onFocusChanged(isFocused: Boolean, direction: Int, from: Rect?) {
        super.onFocusChanged(isFocused, direction, from)
        if (height > 0) hadFocus = isFocused
        light()
    }

    private fun fit() {
        val cols = (width / cellWidth).toInt()
        val rows = (height / cellHeight).toInt()
        // Less is only on the way to another size.
        if (cols >= MIN_COLS && rows >= MIN_ROWS) Core.resize(cols, rows)
    }

    // Drawing

    override fun onDraw(canvas: Canvas) {
        val cells = cells ?: return
        val cols = cells[0]
        val rows = cells[1]
        // Another device's size may not fit: it is then shown smaller, whole.
        scale = min(1f, min(width / (cols * cellWidth), height / (rows * cellHeight)))
        canvas.save()
        canvas.scale(scale, scale)
        for (row in 0 until rows) drawRow(canvas, cells, cols, row)
        drawCursor(canvas, cells, cols)
        canvas.restore()
    }

    private fun drawRow(canvas: Canvas, cells: IntArray, cols: Int, row: Int) {
        val top = row * cellHeight
        val first = HEADER + row * cols * NUMBERS
        var col = 0
        while (col < cols) {
            val color = backgroundOf(cells, first + col * NUMBERS)
            var end = col + 1
            while (end < cols && backgroundOf(cells, first + end * NUMBERS) == color) end++
            if (color != BACKGROUND) {
                paint.color = color
                canvas.drawRect(col * cellWidth, top, end * cellWidth, top + cellHeight, paint)
            }
            col = end
        }
        col = 0
        while (col < cols) {
            val at = first + col * NUMBERS
            val codepoint = cells[at]
            val flags = cells[at + FLAGS]
            if (codepoint == 0 || codepoint == ' '.code && flags and DECORATED == 0) {
                col++
                continue
            }
            run.setLength(0)
            var end = col + 1
            if (codepoint in ASCII) {
                // These are all as wide as the font says, and drawn together.
                run.append(codepoint.toChar())
                while (end < cols) {
                    val next = first + end * NUMBERS
                    if (cells[next] !in ASCII || cells[next + FLAGS] != flags || cells[next + 1] != cells[at + 1] ||
                        cells[next + 2] != cells[at + 2]
                    ) break
                    run.append(cells[next].toChar())
                    end++
                }
            } else if (codepoint < 0) {
                run.append(clusters.getOrElse(-1 - codepoint) { "" })
            } else {
                run.appendCodePoint(codepoint)
            }
            if (flags and WIDE != 0) end = col + 2
            drawText(canvas, foregroundOf(cells, at), flags, col, end, top)
            col = end
        }
    }

    private fun drawText(canvas: Canvas, color: Int, flags: Int, col: Int, end: Int, top: Float) {
        paint.typeface = fonts[flags and (BOLD or ITALIC)]
        paint.color = if (flags and FAINT != 0) color and 0x00FFFFFF or (0x90 shl 24) else color
        val left = col * cellWidth
        canvas.drawText(run, 0, run.length, left, top + baseline, paint)
        val line = density
        if (flags and UNDERLINE != 0) {
            val y = top + baseline + 2 * density
            canvas.drawRect(left, y, end * cellWidth, y + line, paint)
        }
        if (flags and STRIKETHROUGH != 0) {
            val y = top + cellHeight * 0.55f
            canvas.drawRect(left, y, end * cellWidth, y + line, paint)
        }
    }

    private fun drawCursor(canvas: Canvas, cells: IntArray, cols: Int) {
        val (x, y, style) = Triple(cells[2], cells[3], cells[4])
        if (x < 0 || !isCursorLit) return
        val left = x * cellWidth
        val top = y * cellHeight
        paint.color = CURSOR
        when (if (isFocused) style else HOLLOW) {
            0 -> canvas.drawRect(left, top, left + 2 * density, top + cellHeight, paint)
            2 -> canvas.drawRect(left, top + cellHeight - 2 * density, left + cellWidth, top + cellHeight, paint)
            HOLLOW -> {
                paint.style = Paint.Style.STROKE
                paint.strokeWidth = density
                canvas.drawRect(left, top, left + cellWidth, top + cellHeight, paint)
                paint.style = Paint.Style.FILL
            }
            else -> {
                canvas.drawRect(left, top, left + cellWidth, top + cellHeight, paint)
                val at = HEADER + (y * cols + x) * NUMBERS
                if (cells[at] != 0) {
                    run.setLength(0)
                    if (cells[at] < 0) run.append(clusters.getOrElse(-1 - cells[at]) { "" }) else run.appendCodePoint(cells[at])
                    drawText(canvas, BACKGROUND, cells[at + FLAGS] and (BOLD or ITALIC), x, x + 1, top)
                }
            }
        }
    }

    private fun foregroundOf(cells: IntArray, at: Int) =
        if (cells[at + FLAGS] and INVERSE != 0) cells[at + 2].orElse(BACKGROUND) else cells[at + 1].orElse(FOREGROUND)

    private fun backgroundOf(cells: IntArray, at: Int) = when {
        cells[at + FLAGS] and SELECTED != 0 -> SELECTION
        cells[at + FLAGS] and INVERSE != 0 -> cells[at + 1].orElse(FOREGROUND)
        else -> cells[at + 2].orElse(BACKGROUND)
    }

    private fun Int.orElse(color: Int) = if (this == 0) color else this

    // Touch

    private val gestures = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDown(event: MotionEvent): Boolean {
            flight.forceFinished(true)
            touched.set(event.x, event.y)
            return true
        }

        override fun onSingleTapUp(event: MotionEvent): Boolean {
            actions?.finish() ?: performClick()
            return true
        }

        override fun onScroll(from: MotionEvent?, to: MotionEvent, distanceX: Float, distanceY: Float): Boolean {
            scrollBy(distanceY)
            return true
        }

        override fun onFling(from: MotionEvent?, to: MotionEvent, velocityX: Float, velocityY: Float): Boolean {
            flown = 0
            flight.fling(0, 0, 0, -velocityY.toInt(), 0, 0, -FAR, FAR)
            postInvalidateOnAnimation()
            return true
        }

        override fun onLongPress(event: MotionEvent) {
            if (pinch.isInProgress) return
            performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
            // As a double click: the word that is there, and more by words as the finger moves.
            isSelecting = true
            selectedFrom.set(event.x, event.y)
            for (action in listOf(PRESS, RELEASE, PRESS)) select(action, event)
        }
    })

    private fun scrollBy(distance: Float) {
        scrolled += distance / (cellHeight * scale)
        val lines = scrolled.toInt()
        if (lines == 0) return
        scrolled -= lines
        Core.wheel(lines, touched.x, touched.y, cellWidth * scale, cellHeight * scale)
    }

    override fun computeScroll() {
        if (!flight.computeScrollOffset()) return
        scrollBy((flight.currY - flown).toFloat())
        flown = flight.currY
        postInvalidateOnAnimation()
    }

    // Selecting

    private fun select(action: Int, event: MotionEvent) {
        touched.set(event.x, event.y)
        Core.select(action, event.x, event.y, cellWidth * scale, cellHeight * scale, event.eventTime)
    }

    private fun offer() {
        val link = Core.linkAt(touched.x, touched.y, cellWidth * scale, cellHeight * scale)
        if (Core.selected() == null && link == null) return
        actions = startActionMode(Offered(link), ActionMode.TYPE_FLOATING)
    }

    private fun copy(text: String?) {
        if (text.isNullOrEmpty()) return
        context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("AgentTerm", text))
    }

    /** What can be done with what is selected, in the system's own menu beside it. */
    private inner class Offered(private val link: String?) : ActionMode.Callback2() {
        override fun onCreateActionMode(mode: ActionMode, menu: Menu): Boolean {
            val names = if (link == null) emptyList() else listOf(R.string.open_link, R.string.copy_link)
            (names + R.string.copy + R.string.select_all).forEachIndexed { index, name -> menu.add(Menu.NONE, name, index, name) }
            return true
        }

        override fun onPrepareActionMode(mode: ActionMode, menu: Menu) = false

        override fun onActionItemClicked(mode: ActionMode, item: MenuItem): Boolean {
            when (item.itemId) {
                R.string.open_link -> link?.let { browse(context, it) }
                R.string.copy_link -> copy(link)
                R.string.copy -> copy(Core.selected())
                R.string.select_all -> {
                    Core.act("selectAll", null)
                    return true
                }
            }
            mode.finish()
            return true
        }

        override fun onDestroyActionMode(mode: ActionMode) {
            actions = null
            Core.act("clearSelection", null)
        }

        override fun onGetContentRect(mode: ActionMode, view: View, rect: Rect) {
            val line = cellHeight * scale
            val (top, bottom) = minOf(touched.y, selectedFrom.y) - line to maxOf(touched.y, selectedFrom.y) + line
            val (left, right) = minOf(touched.x, selectedFrom.x) to maxOf(touched.x, selectedFrom.x)
            rect.set(left.toInt(), top.toInt().coerceAtLeast(0), right.toInt() + 1, bottom.toInt().coerceAtMost(height))
        }
    }

    private val pinch = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(detector: ScaleGestureDetector): Boolean {
            val size = (fontSize * detector.scaleFactor).coerceIn(Preferences.FONT_SIZES)
            if ((size * 2).roundToInt() == (fontSize * 2).roundToInt()) return false
            fontSize = size
            measureFont()
            fit()
            invalidate()
            return true
        }

        override fun onScaleEnd(detector: ScaleGestureDetector) =
            Preferences.changeFontSize(fontSize)
    })

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!isSelecting) pinch.onTouchEvent(event)
        if (!pinch.isInProgress) gestures.onTouchEvent(event)
        if (isSelecting) when (event.actionMasked) {
            MotionEvent.ACTION_MOVE -> select(MOVE, event)
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                isSelecting = false
                select(RELEASE, event)
                offer()
            }
        }
        return true
    }

    override fun performClick(): Boolean {
        super.performClick()
        requestFocus()
        context.getSystemService(InputMethodManager::class.java).showSoftInput(this, 0)
        return true
    }

    // Typing

    override fun onCheckIsTextEditor() = true

    override fun onCreateInputConnection(info: EditorInfo): InputConnection {
        info.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        info.imeOptions = EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_ACTION_NONE
        return Typing()
    }

    /** Text is sent as it is composed: what a keyboard then changes, as for "ê" after "e", is rubbed out first. */
    private inner class Typing : BaseInputConnection(this, false) {
        private var composing = ""

        private fun replace(text: String) {
            val same = composing.commonPrefixWith(text).let { if (it.lastOrNull()?.isHighSurrogate() == true) it.dropLast(1) else it }
            repeat(composing.codePointCount(same.length, composing.length)) { Core.press(Key.BACKSPACE) }
            send(text.substring(same.length))
        }

        override fun setComposingText(text: CharSequence, cursor: Int): Boolean {
            replace(text.toString())
            composing = text.toString()
            return true
        }

        override fun commitText(text: CharSequence, cursor: Int): Boolean {
            replace(text.toString())
            composing = ""
            return true
        }

        override fun finishComposingText(): Boolean {
            composing = ""
            return true
        }

        override fun deleteSurroundingText(before: Int, after: Int): Boolean {
            composing = ""
            repeat(before) { Core.press(Key.BACKSPACE) }
            repeat(after) { Core.press(Key.DELETE) }
            return true
        }

        override fun performEditorAction(action: Int): Boolean {
            Core.press(Key.ENTER, heldKeys.take())
            return true
        }

        override fun sendKeyEvent(event: KeyEvent): Boolean {
            if (event.action == KeyEvent.ACTION_DOWN) onKeyDown(event.keyCode, event)
            return true
        }
    }

    private fun send(text: String) {
        val lines = text.split('\n')
        lines.forEachIndexed { index, line ->
            if (index > 0) Core.press(Key.ENTER)
            if (line.isNotEmpty()) Core.type(line, heldKeys.take())
        }
    }

    override fun onKeyDown(code: Int, event: KeyEvent): Boolean {
        val held = heldOn(event)
        val key = KEYS[code]
        if (key != null) {
            Core.press(key, held or heldKeys.take())
            return true
        }
        val character = event.getUnicodeChar(event.metaState and (KeyEvent.META_CTRL_MASK or KeyEvent.META_ALT_MASK).inv())
        if (character == 0 || event.isSystem) return super.onKeyDown(code, event)
        val text = String(Character.toChars(character and CHARACTER_MASK))
        Core.type(text, (held and Core.SHIFT.inv()) or heldKeys.take())
        return true
    }

    private fun heldOn(event: KeyEvent) =
        (if (event.isShiftPressed) Core.SHIFT else 0) or
            (if (event.isCtrlPressed) Core.CONTROL else 0) or
            (if (event.isAltPressed) Core.ALT else 0)

    companion object {
        const val BACKGROUND = 0xFF0E1116.toInt()
        private const val FOREGROUND = 0xFFE6EDF3.toInt()
        private const val CURSOR = 0xFF7EE787.toInt()
        private const val SELECTION = 0xFF2F5F9E.toInt()
        private const val BLINK = 530L

        /** Farther than any fling goes. */
        private const val FAR = 1_000_000

        // As the core numbers what a finger does.
        private const val PRESS = 0
        private const val RELEASE = 1
        private const val MOVE = 2
        private const val MIN_COLS = 10
        private const val MIN_ROWS = 2

        // As the core lays a screen out.
        private const val HEADER = 5
        private const val NUMBERS = 4
        private const val FLAGS = 3
        private const val BOLD = 1
        private const val ITALIC = 1 shl 1
        private const val FAINT = 1 shl 2
        private const val INVERSE = 1 shl 4
        private const val STRIKETHROUGH = 1 shl 6
        private const val UNDERLINE = 7 shl 8
        private const val WIDE = 1 shl 16
        private const val SELECTED = 1 shl 17
        private const val DECORATED = UNDERLINE or STRIKETHROUGH
        private const val HOLLOW = 3
        private val ASCII = 32..126
        private const val CHARACTER_MASK = 0x7FFFFFFF

        private val KEYS = mapOf(
            KeyEvent.KEYCODE_ESCAPE to Key.ESCAPE,
            KeyEvent.KEYCODE_TAB to Key.TAB,
            KeyEvent.KEYCODE_ENTER to Key.ENTER,
            KeyEvent.KEYCODE_NUMPAD_ENTER to Key.ENTER,
            KeyEvent.KEYCODE_DEL to Key.BACKSPACE,
            KeyEvent.KEYCODE_FORWARD_DEL to Key.DELETE,
            KeyEvent.KEYCODE_DPAD_UP to Key.UP,
            KeyEvent.KEYCODE_DPAD_DOWN to Key.DOWN,
            KeyEvent.KEYCODE_DPAD_LEFT to Key.LEFT,
            KeyEvent.KEYCODE_DPAD_RIGHT to Key.RIGHT,
            KeyEvent.KEYCODE_MOVE_HOME to Key.HOME,
            KeyEvent.KEYCODE_MOVE_END to Key.END,
            KeyEvent.KEYCODE_PAGE_UP to Key.PAGE_UP,
            KeyEvent.KEYCODE_PAGE_DOWN to Key.PAGE_DOWN,
        )
    }
}
