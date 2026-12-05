import WebKit

/// Fixes two faults WebKit has with a page's `document.execCommand('copy')` on an iPhone, which
/// Safari there has as well. Google Calendar's desktop site trips on both (Copy link says "Failed
/// to copy to clipboard"):
/// - It copies what the page's copy listener supplied, yet returns false, so the page says it failed.
///   The page is told it copied.
/// - It refuses a copy made more than about a second after the tap, as a page's is when it fetches
///   the link first. The Clipboard API allows a few seconds, so such a copy is made through it: the
///   page's copy listeners are asked what they'd copy (on a copy event of the script's own, sent where
///   WebKit sends one), else the selection's text is taken (never a password field's), and that is
///   written with `navigator.clipboard.write`. The page is told it copied without waiting for the
///   write, which the Clipboard API decides later; it's only tried while that counts the tap as
///   recent (`navigator.userActivation.isActive`). A selection loses its formatting this way.
///
/// The Mac's WebKit refuses a late copy too, so the Mac app makes them as well, though its Safari
/// doesn't. Pages get nothing new from this: everything it writes, the page could have written through
/// `navigator.clipboard` itself, under the same rule.
/// In the page's world, since that's where the page calls `execCommand`, and in every frame.
enum CopyCommandScript {
    static let userScript = WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false,
                                         in: .page)

    static let source = """
        (() => {
          const own = Object.getOwnPropertyDescriptor(Document.prototype, 'execCommand')
          if (!own || typeof own.value !== 'function') return
          const execCommand = own.value
          const addEventListener = EventTarget.prototype.addEventListener
          const dispatchEvent = EventTarget.prototype.dispatchEvent
          // Only in secure contexts; without it a late copy isn't made, but the first fault is still fixed.
          const clipboard = navigator.clipboard
          const write = clipboard && typeof ClipboardItem === 'function' && typeof DataTransfer === 'function'
            ? clipboard.write.bind(clipboard) : null

          // WebKit's copy event for the execCommand under way. Registered before any of the page's, on
          // the window, so no listener of the page's can stop it being seen.
          let copying = 0
          let copyEvent = null
          addEventListener.call(window, 'copy', (event) => {
            if (copying > 0 && event.isTrusted) copyEvent = event
          }, true)

          const selectedText = (document) => {
            const field = document.activeElement
            if (field instanceof HTMLTextAreaElement || field instanceof HTMLInputElement) {
              if (field.type === 'password') return ''
              try {
                if (field.selectionEnd > field.selectionStart) return field.value.slice(field.selectionStart, field.selectionEnd)
              } catch {}
            }
            return String(document.getSelection() ?? '')
          }

          // Where WebKit sends a copy event: the element the selection starts in, else the body.
          const copyTarget = (document) => {
            const field = document.activeElement
            if (field instanceof HTMLTextAreaElement || field instanceof HTMLInputElement) return field
            const selection = document.getSelection()
            if (selection && selection.rangeCount > 0) {
              const start = selection.getRangeAt(0).startContainer
              const element = start.nodeType === Node.ELEMENT_NODE ? start : start.parentElement
              if (element) return element
            }
            return document.body ?? document.documentElement
          }

          // What a copy would put on the clipboard: what the page's copy listeners supply, else the selection.
          const pageCopy = (document) => {
            const data = new DataTransfer()
            const event = new ClipboardEvent('copy', { clipboardData: data, bubbles: true, cancelable: true, composed: true })
            dispatchEvent.call(copyTarget(document), event)
            const items = {}
            if (event.defaultPrevented) {
              for (const type of ['text/plain', 'text/html', 'text/uri-list']) {
                const value = data.getData(type)
                if (value) items[type] = new Blob([value], { type })
              }
            } else {
              const text = selectedText(document)
              if (text) items['text/plain'] = new Blob([text], { type: 'text/plain' })
            }
            return items
          }

          // A method, so it's named execCommand and can't be called with `new`, as WebKit's.
          const { execCommand: copyingExecCommand } = {
            execCommand(command, ...rest) {
              // A copy listener's own copy, or another frame's document, is left to WebKit.
              if (copying > 0 || String(command).toLowerCase() !== 'copy' || !(this instanceof Document)
                  || this.defaultView !== window) {
                return execCommand.call(this, command, ...rest)
              }
              copying += 1
              copyEvent = null
              try {
                if (execCommand.call(this, command, ...rest)) return true
                // WebKit copied what the page's listener supplied, and says it didn't.
                if (copyEvent) return copyEvent.defaultPrevented
                // Too long after the tap for execCommand; maybe not for the Clipboard API.
                if (!write || !navigator.userActivation?.isActive) return false
                const items = pageCopy(this)
                if (Object.keys(items).length === 0) return false
                write([new ClipboardItem(items)]).catch(() => {})
                return true
              } finally {
                copying -= 1
                copyEvent = null
              }
            },
          }
          Object.defineProperty(Document.prototype, 'execCommand', { ...own, value: copyingExecCommand })
        })()
        """
}
