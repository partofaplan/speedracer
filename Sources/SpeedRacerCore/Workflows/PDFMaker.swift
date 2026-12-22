import AppKit
import PDFKit
import WebKit

/// Prints a page to a PDF file.
///
/// The page may have been written by a model, so it is given nothing to do harm with: its scripts are off, every address
/// but the page itself is blocked, it cannot send the view elsewhere, and it is stored nowhere.
@MainActor
public final class PDFMaker: NSObject, WKNavigationDelegate {
    public struct Result: Equatable, Sendable {
        public var pageCount: Int
        public var note: String?
    }

    /// Longer than any page should take. A page that takes this long is stuck.
    private static let patience = Duration.seconds(90)
    /// A page that runs on past this is a mistake.
    static let mostPages = 200
    nonisolated private static let margin: CGFloat = 54
    private static var blocker: WKContentRuleList?

    /// Where macOS prints to. The finished file is made from it.
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("speedracer-\(UUID().uuidString).pdf")
    /// Printing is run from a window, which is never shown.
    private var window: NSWindow?
    private var pending: CheckedContinuation<Void, Error>?
    private var hasLoaded = false
    private var isPrinting = false

    /// Prints a page to `url`, replacing what is there. `title` goes in the file's details.
    public static func make(html: String, options: WorkflowDocumentOptions, title: String, to url: URL) async throws -> Result {
        let maker = PDFMaker()
        defer { maker.clearUp() }
        let text = try await maker.print(html, on: options.paper.size)
        try Task.checkCancellation()
        return try finish(maker.file, title: title, numbersPages: options.numbersPages, text: text, to: url)
    }

    /// Takes down what a page was printed from. A print that was given up goes on for a moment, and needs it until then.
    private func clearUp() {
        guard !isPrinting else { return }
        (window?.contentView as? WKWebView)?.stopLoading()
        window?.contentView = nil
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: Printing

    /// The room on a sheet of paper, as a page measures it. WebKit lays a page out a quarter wider than the paper and shrinks it to fit. At
    /// that width lines break in the same places on a screen as in print, so what is measured there holds on paper.
    nonisolated static func sheet(of paper: CGSize) -> CGSize {
        CGSize(width: (paper.width - 2 * margin) * 1.25, height: (paper.height - 2 * margin) * 1.25)
    }

    /// Prints the page as it is, and returns its text.
    private func print(_ html: String, on paper: CGSize) async throws -> String {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.shouldPrintBackgrounds = true
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(try await Self.blocksEverything())

        let size = Self.sheet(of: paper)
        let view = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration)
        view.navigationDelegate = self
        // Rules that a page has for paper count while it is measured, too.
        view.mediaType = "print"
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Paper is white, also when the Mac is dark.
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        self.window = window
        let alarm = Task {
            try await Task.sleep(for: Self.patience)
            settle(.failure(EngineError("Laying out the PDF took too long.")))
        }
        defer { alarm.cancel() }

        try await untilSettled { view.loadHTMLString(html, baseURL: nil) }
        // The app's own script, which runs apart from the page.
        var text: String?
        try await untilSettled {
            view.callAsyncJavaScript(Self.fitsPaper, arguments: ["sheet": Double(size.height)], in: nil, in: .defaultClient) { [weak self] result in
                text = (try? result.get()) as? String
                self?.settle(result.map { _ in })
            }
        }

        let info = NSPrintInfo()
        info.paperSize = paper
        (info.topMargin, info.bottomMargin, info.leftMargin, info.rightMargin) = (Self.margin, Self.margin, Self.margin, Self.margin)
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        let details = info.dictionary()
        details[NSPrintInfo.AttributeKey.jobSavingURL] = file
        details[NSPrintInfo.AttributeKey.allPages] = false
        details[NSPrintInfo.AttributeKey.firstPage] = 1
        details[NSPrintInfo.AttributeKey.lastPage] = Self.mostPages
        let operation = view.printOperation(with: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        // Without a size of its own the view that is printed has none, and the file comes out empty.
        operation.view?.frame = view.bounds
        try await untilSettled {
            isPrinting = true
            // The printer does not hold on to whom it reports to, and reports even when nobody waits any more.
            operation.runModal(for: window, delegate: self, didRun: #selector(didPrint(_:success:context:)), contextInfo: Unmanaged.passRetained(self).toOpaque())
        }
        return text ?? ""
    }

    /// Makes the page fit sheets of paper, `sheet` tall each, and break well over them. Answers with its text.
    ///
    /// Pages are designed for screens as a rule. WebKit shrinks one that is too wide, but only so far, and cuts off the rest. So what can
    /// be narrower or wrap is made to, tables are made smaller by themselves, which leaves the other text its size, and what is still too
    /// wide takes the whole page with it.
    ///
    /// Rows of columns, boxes and small tables are kept whole where they fit on a sheet. Headings need more, as WebKit does not keep one
    /// with what follows it when it prints: something that cannot be split, as tall as the heading and what has to stay with it, takes
    /// them to the next page together, and pulls back the room it took. A table's first rows are kept together the same way.
    private static let fitsPaper = """
        const body = document.body, page = document.documentElement;
        if (!body) return '';
        const set = (part, name, value) => part.style.setProperty(name, value, 'important');

        // Some versions of WebKit measure a part that was made smaller in units of its own size.
        const probe = document.createElement('div');
        probe.style.cssText = 'width:100px;height:0;zoom:0.5';
        body.append(probe);
        const measuresOwnUnits = probe.getBoundingClientRect().width > 75;
        probe.remove();
        const place = (part) => {
            const rect = part.getBoundingClientRect(), unit = measuresOwnUnits ? parseFloat(part.style.zoom) || 1 : 1;
            return { top: rect.top * unit, bottom: rect.bottom * unit, width: rect.width * unit, height: rect.height * unit };
        };
        // The width of a sheet of Letter paper, which is the wider one, and a little more.
        const widest = 820;
        const isRow = (part) => /(grid|flex)$/.test(getComputedStyle(part).display);
        const isBlock = (part) => /^(block|flow-root)$/.test(getComputedStyle(part).display);
        const isTooWide = (part) => part.scrollWidth > part.clientWidth + 1;
        const isPlacedByHand = (part) => /absolute|fixed/.test(getComputedStyle(part).position);
        const box = (part) => part.getBoundingClientRect();
        // Whether columns stick out of their row. An ornament over its edge is meant to.
        const sticksOut = (part) => isTooWide(part) && [...part.children].some((one) => !isPlacedByHand(one) && (box(one).right > box(part).right + 1 || box(one).left < box(part).left - 1));
        // Whether something reaches below a part that should not. Where pictures are cropped that is only text, and what is placed by hand is
        // where it is meant to be.
        const runsOver = (part) => {
            if (part.scrollHeight <= part.clientHeight + 1) return false;
            const bottom = box(part).bottom + 1, crops = /hidden|clip/.test(getComputedStyle(part).overflowY), range = document.createRange();
            const all = document.createTreeWalker(part, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, (one) => one.nodeType === 1 && isPlacedByHand(one) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT);
            while (all.nextNode()) {
                const one = all.currentNode, isText = one.nodeType === 3;
                if (isText ? !one.data.trim() : crops) continue;
                if (isText) range.selectNodeContents(one);
                if (box(isText ? range : one).bottom > bottom) return true;
            }
            return false;
        };
        // How wide what is in a part can be.
        const room = (part) => {
            const style = getComputedStyle(part);
            return part.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight);
        };

        // A table in a grid says that it is as wide as the grid makes it, however far its cells stick out.
        const span = (table, cells) => {
            let { left, right } = box(table);
            for (const cell of cells) { const own = box(cell); left = Math.min(left, own.left); right = Math.max(right, own.right); }
            return (right - left) * (measuresOwnUnits ? parseFloat(table.style.zoom) || 1 : 1);
        };
        // Makes code and tables that are too wide fit where they are.
        const fit = (whole) => {
            for (const code of whole.querySelectorAll('pre')) {
                if (!isTooWide(code)) continue;
                set(code, 'white-space', 'pre-wrap');
                set(code, 'overflow-wrap', 'anywhere');
            }
            for (const table of whole.querySelectorAll('table')) {
                const space = room(table.parentElement), cells = [...table.querySelectorAll('th, td')];
                // Columns of a fixed width print over each other when they are too narrow.
                if (getComputedStyle(table).tableLayout === 'fixed' && cells.some(isTooWide)) set(table, 'table-layout', 'auto');
                if (!(space > 0) || span(table, cells) <= space + 1) continue;
                set(table, 'width', '100%');
                set(table, 'min-width', '0');
                // Lines may break, and so may web addresses. Other words stay whole, and the table gets smaller.
                for (const cell of cells) {
                    set(cell, 'min-width', '0');
                    set(cell, 'white-space', 'normal');
                    if (/\\S{25}/.test(cell.textContent)) set(cell, 'overflow-wrap', 'anywhere');
                }
                for (let size = 1, tries = 0; tries < 10; tries++) {
                    const width = span(table, cells);
                    if (width <= space + 1) break;
                    size *= Math.min(0.97, space / width);
                    table.style.zoom = size;
                }
            }
        };

        // What moves is printed the way it ends up.
        for (const motion of document.getAnimations()) try { motion.finish(); } catch { motion.cancel(); }
        const parts = [body, ...body.querySelectorAll('*')].filter((part) => !part.ownerSVGElement), rows = [];
        for (const part of parts) {
            const style = getComputedStyle(part), space = room(part.parentElement);
            // What scrolls on a screen is cut off on paper.
            if (/auto|scroll/.test(style.overflowX + style.overflowY)) set(part, 'overflow', 'visible');
            // A sheet of paper drawn on the page has the width that goes with its height.
            if (parseFloat(style.minHeight) > 1000 && parseFloat(style.maxWidth) > space && parseFloat(style.maxWidth) <= widest) set(part, 'width', style.maxWidth);
            // A width made for a screen is no wider than the paper. One that is made for paper stays, and the page is made smaller with
            // its margins and all. A drawing that does not say how it scales would be cut.
            if (space > 0 && place(part).width > Math.max(space, widest) + 1 && /static|relative/.test(style.position) && !/^table/.test(style.display) && (part.tagName !== 'svg' || part.hasAttribute('viewBox'))) {
                set(part, 'min-width', '0');
                set(part, 'max-width', '100%');
                set(part, 'box-sizing', 'border-box');
            }
            // Columns may be as narrow as the paper makes them.
            if (isRow(part) && sticksOut(part)) {
                rows.push(part);
                for (const child of part.children) set(child, 'min-width', '0');
            }
        }
        for (const part of rows.reverse()) {
            // Code and tables are made to fit first, as columns grow with what is in them. Then the words in columns that stand side by side
            // are kept whole, and a column there is no room for goes on the next line.
            fit(part);
            const columns = [...part.children].filter((one) => !isPlacedByHand(one) && box(one).height);
            if (columns.some((one, index) => index && box(one).top < box(columns[index - 1]).bottom - 1)) {
                const text = document.createTreeWalker(part, NodeFilter.SHOW_TEXT);
                while (text.nextNode()) if (/\\S{25}/.test(text.currentNode.data)) set(text.currentNode.parentElement, 'overflow-wrap', 'anywhere');
                for (const one of columns) set(one, 'min-width', 'min-content');
                if (sticksOut(part)) set(part, 'flex-wrap', 'wrap');
            }
            // What is centered in too little room sticks out to the left as well, where nothing is printed.
            if (sticksOut(part)) for (const way of ['justify-content', 'justify-items', 'align-items']) {
                const value = getComputedStyle(part).getPropertyValue(way);
                if (!/^(center|(flex-)?end|right)$/.test(value)) continue;
                set(part, way, `safe ${value}`);
                if (getComputedStyle(part).getPropertyValue(way) === value) set(part, way, 'start');
            }
        }
        fit(body);
        if (page.scrollWidth > page.clientWidth * 1.5) body.style.zoom = page.clientWidth * 1.45 / page.scrollWidth;

        // What is too long for its box runs over what follows, or is cut off. The box grows, which what is as tall as a share of it must not
        // notice: the bars of a chart would be gone.
        for (const part of parts.reverse()) {
            if (/^(svg|img)$/i.test(part.tagName) || !runsOver(part)) continue;
            const inner = [...part.querySelectorAll('*')].map((one) => [one, getComputedStyle(one).height]);
            for (const [name, value] of [['min-height', getComputedStyle(part).height], ['height', 'auto'], ['max-height', 'none'], ['aspect-ratio', 'auto']]) set(part, name, value);
            for (const [one, height] of inner) if (parseFloat(getComputedStyle(one).height) < parseFloat(height) - 1) set(one, 'height', height);
        }

        // Grids and flexboxes are split anywhere, even through the middle of a card. One that is longer than a sheet is taken apart into its rows,
        // which can be kept whole. Where there is one thing to a row, it only has to stop being a grid.
        for (const part of [body, ...body.querySelectorAll('*')]) {
            if (!isRow(part) || place(part).height < sheet * 0.9) continue;
            // One that was only made that tall, and has less in it, is a sheet, which is seen to below.
            const own = part.style.cssText;
            set(part, 'height', 'auto');
            set(part, 'min-height', '0');
            const isSheet = place(part).height < sheet * 0.9;
            part.style.cssText = own;
            if (isSheet) continue;
            const items = [...part.children].filter((one) => place(one).height), rows = [];
            for (const one of items) {
                const { top, bottom } = place(one), row = rows.at(-1);
                if (row && top < row.bottom - 1) { row.items.push(one); row.top = Math.min(row.top, top); row.bottom = Math.max(row.bottom, bottom); }
                else rows.push({ items: [one], top, bottom });
            }
            // Those that overlap, or are not in the order they are written in, stay as they are.
            if (rows.length < 2 || items.some(isPlacedByHand) || rows.some((row, index) => index && row.top < rows[index - 1].bottom - 1)) continue;
            const side = (one) => one.getBoundingClientRect().left, sides = items.map((one) => [side(one), place(one).width]);
            const hasMoved = () => items.some((one, index) => Math.abs(side(one) - sides[index][0]) > 1 || Math.abs(place(one).width - sides[index][1]) > 1);
            const space = rows.map((row, index) => index ? Math.max(0, row.top - rows[index - 1].bottom) : 0);
            const before = [part, ...items].map((one) => one.style.cssText);
            const undo = () => [part, ...items].forEach((one, index) => { one.style.cssText = before[index]; });
            if (rows.length === items.length) {
                set(part, 'display', 'block');
                items.forEach((one, index) => {
                    if (getComputedStyle(one).display === 'block') set(one, 'display', 'flow-root');
                    if (index) set(one, 'margin-top', `${space[index]}px`);
                    if (index < items.length - 1) set(one, 'margin-bottom', '0');
                    if (Math.abs(place(one).width - sides[index][1]) > 1) { set(one, 'box-sizing', 'border-box'); set(one, 'width', `${sides[index][1]}px`); }
                    if (Math.abs(side(one) - sides[index][0]) > 1) { set(one, 'margin-right', '0'); set(one, 'margin-left', `${parseFloat(getComputedStyle(one).marginLeft) + sides[index][0] - side(one)}px`); }
                });
                if (hasMoved()) undo();
                continue;
            }
            // A card may look as it does for being the first or an even one, which it is not in a row of its own.
            const names = [...getComputedStyle(part)].filter((name) => !/^(width|height|inline-size|block-size|top|right|bottom|left|inset.*|.*-origin)$/.test(name));
            const look = (one) => { const style = getComputedStyle(one); return names.map((name) => style.getPropertyValue(name)); };
            const looks = items.map(look), more = rows.slice(1).map(() => part.cloneNode(false));
            [part, ...more].forEach((row, index) => {
                set(row, 'min-height', '0');
                set(row, 'grid-template-rows', 'none');
                if (rows[index].items.every((one) => place(one).top < rows[index].top + 1)) set(row, 'row-gap', '0');
                if (index) {
                    for (const [name, value] of [['margin-top', '0'], ['border-top-width', '0'], ['padding-top', `${space[index]}px`], ['counter-reset', 'none']]) set(row, name, value);
                    (more[index - 2] ?? part).after(row);
                    row.append(...rows[index].items);
                }
                if (index < more.length) for (const name of ['margin-bottom', 'border-bottom-width', 'padding-bottom']) set(row, name, '0');
            });
            items.forEach((one, index) => look(one).forEach((value, which) => { if (value !== looks[index][which]) set(one, names[which], looks[index][which]); }));
            if (hasMoved()) {
                part.append(...items);
                more.forEach((row) => row.remove());
                undo();
            }
        }

        // A part made as tall as paper is a sheet, and gets one to itself. With the margins in and around it, it would end on a second one that
        // is empty.
        const full = sheet * Math.max(1, page.scrollWidth / page.clientWidth) - 2;
        const beside = (part, way) => {
            let one = part[way];
            while (one && !place(one).height) one = one[way];
            return one;
        };
        for (const part of [body, ...body.querySelectorAll('*')]) {
            const height = place(part).height;
            if (height < full * 0.9 || height > full * 1.6) continue;
            set(part, 'height', 'auto');
            set(part, 'min-height', '0');
            // It is only as tall as what is in it.
            if (place(part).height >= height - 1) continue;
            const around = part.parentElement;
            // Where there are only sheets, what they lie on is a desk, and not on paper.
            if (getComputedStyle(part).backgroundColor !== 'rgba(0, 0, 0, 0)' && [...around.children].every((one) => one === part || !place(one).height || place(one).height >= full * 0.9)) {
                for (let one = around; one; one = one.parentElement) set(one, 'background', 'none');
            }
            // Paper has other proportions, and margins of its own. What is in the part comes before the space around that.
            const natural = part.style.cssText;
            for (const side of ['padding-bottom', 'padding-top']) {
                const excess = place(part).height - full;
                if (excess > 0) set(part, side, `${Math.max(0, parseFloat(getComputedStyle(part).getPropertyValue(side)) - excess)}px`);
            }
            if (place(part).height > full + 1) { part.style.cssText = natural; continue; }
            const style = getComputedStyle(part), sides = ['paddingTop', 'paddingBottom', 'borderTopWidth', 'borderBottomWidth'];
            if (style.display === 'block') set(part, 'display', 'flow-root');
            set(part, 'min-height', `${full - (style.boxSizing === 'border-box' ? 0 : sides.reduce((sum, side) => sum + parseFloat(style[side]), 0))}px`);
            const whole = isRow(around) ? around : part;
            for (const [side, way, turn] of [['top', 'previousElementSibling', 'break-before'], ['bottom', 'nextElementSibling', 'break-after']]) {
                set(whole, `margin-${side}`, '0');
                let one = whole;
                while (one !== body && !beside(one, way)) {
                    one = one.parentElement;
                    for (const edge of [`margin-${side}`, `padding-${side}`, `border-${side}-width`]) set(one, edge, '0');
                }
                set(whole, turn, one === body ? 'auto' : 'page');
            }
        }

        for (const part of body.querySelectorAll('*')) {
            const style = getComputedStyle(part), rows = isRow(part);
            const isBox = part.tagName === 'TABLE' || isBlock(part) && (style.borderTopStyle !== 'none' || style.backgroundImage !== 'none' || style.backgroundColor !== 'rgba(0, 0, 0, 0)');
            if ((rows || isBox) && place(part).height < sheet * (rows ? 0.9 : 0.4)) part.style.breakInside = 'avoid';
        }
        const isKept = (part) => getComputedStyle(part).breakInside === 'avoid';
        // What comes below a part, unless that is outside of something that is not split.
        const after = (part) => {
            for (let one = part; one !== body && isBlock(one.parentElement); one = one.parentElement) {
                let next = beside(one, 'nextElementSibling');
                while (next && isPlacedByHand(next)) next = beside(next, 'nextElementSibling');
                if (next) return next;
                if (isKept(one.parentElement)) return null;
            }
            return null;
        };
        const first = (part) => [...part.children].find((one) => place(one).height);
        const opensWithHeading = (part) => /^H\\d$/.test(part.tagName) || !isKept(part) && !!first(part) && opensWithHeading(first(part));
        // How much of a part has to be on the page of the heading above it: all of what is not split, which goes for up to five lines of
        // text as well, the first rows of a table, and three lines of anything else.
        const start = (part) => {
            const style = getComputedStyle(part), { top, height } = place(part);
            if (isKept(part) || /^(img|svg|canvas|video)$/i.test(part.tagName)) return height;
            if (/^H\\d$/.test(part.tagName)) return reach(part);
            if (part.tagName === 'TABLE') {
                const row = part.rows[Math.min(1, part.rows.length - 1)], rows = row ? place(row).bottom - top : 0;
                return Math.max(Math.min(height, 90), rows < sheet * 0.4 ? rows : 0);
            }
            const line = parseFloat(style.lineHeight) || parseFloat(style.fontSize) * 1.3, lines = height < line * 5.5 ? height : line * 3;
            const one = first(part), above = one ? place(one).top - top : lines;
            return above < lines ? Math.max(lines, above + start(one)) : lines;
        };
        // How far that is from the top of the heading. A line or two below it are not enough, unless the next heading follows.
        const reach = (part) => {
            const { top, bottom } = place(part);
            let end = bottom;
            for (let next = after(part); next && end < bottom + 60 && (end === bottom || !opensWithHeading(next)); next = after(next)) end = Math.max(end, place(next).top + start(next));
            return end - top < full ? end - top : bottom - top + 60;
        };
        // Rows are split as well, between the lines in their cells. Where no cell spans several of them, each row becomes a table of its own,
        // which is kept whole like any other box. Its columns are as wide as they were, and a table that comes out different is put back.
        const style = (part, values) => Object.entries(values).forEach(([name, value]) => set(part, name, value));
        const border = (part, side) => {
            const [width, kind, color] = ['width', 'style', 'color'].map((name) => getComputedStyle(part).getPropertyValue(`border-${side}-${name}`));
            return kind === 'none' ? null : `${width} ${kind} ${color}`;
        };
        for (const table of body.querySelectorAll('table')) {
            const rows = [...table.rows].filter((row) => box(row).height).map((row) => ({ row, cells: [...row.cells] })), groups = [...table.children];
            const isPlain = getComputedStyle(table).display === 'table' && rows.every(({ row, cells }) => getComputedStyle(row).display === 'table-row' && cells.length && cells.every((cell) => cell.rowSpan === 1 && getComputedStyle(cell).display === 'table-cell'));
            if (isKept(table) || !isPlain || !rows.length || table.parentElement.closest('table')) continue;
            const unit = measuresOwnUnits ? 1 : 1 / (parseFloat(table.style.zoom) || 1), sharesBorders = getComputedStyle(table).borderCollapse === 'collapse';
            const measure = () => rows.map(({ cells }) => cells.map((cell) => ['left', 'width', 'height', 'top', 'bottom'].map((side) => box(cell)[side] * unit)));
            const before = measure(), { width, height } = box(table);
            rows.forEach((one, index) => {
                const { row } = one, group = row.parentElement;
                one.style = { display: 'table', 'table-layout': 'fixed', 'box-sizing': 'border-box', width: `${(sharesBorders ? width : box(row).width) * unit}px`, margin: '0', padding: '0', 'break-inside': box(row).height * unit > sheet * 0.4 ? 'auto' : 'avoid' };
                // Where borders are shared, those of the table and its groups are drawn by the rows at their edges. Otherwise rows have none.
                const opens = rows[index - 1]?.row.parentElement !== group, closes = rows[index + 1]?.row.parentElement !== group;
                for (const [side, parts] of [['left', [row, group, table]], ['right', [row, group, table]], ['top', [row, opens && group, !index && table]], ['bottom', [row, closes && group, index === rows.length - 1 && table]]]) {
                    one.style[`border-${side}`] = sharesBorders && parts.map((part) => part && border(part, side)).find(Boolean) || '0';
                }
            });
            const changed = [table, ...groups, ...rows.flatMap(({ row, cells }) => [row, ...cells])], natural = changed.map((part) => part.style.cssText);
            style(table, { display: 'block', 'box-sizing': 'border-box', width: `${width * unit}px`, ...(sharesBorders && { border: '0', padding: '0' }) });
            for (const group of groups) {
                if (/^col/i.test(group.tagName)) set(group, 'display', 'none');
                else if (getComputedStyle(group).display !== 'none') style(group, group.tagName === 'CAPTION' ? { display: 'block' } : { display: 'block', margin: '0', padding: '0', border: '0' });
            }
            rows.forEach((one, index) => {
                style(one.row, one.style);
                one.cells.forEach((cell, which) => style(cell, { 'box-sizing': 'border-box', width: `${before[index][which][1]}px` }));
            });
            // Between two rows there is as much space as before, or a border that they share.
            const space = (all, index) => Math.min(...all[index].map((cell) => cell[3])) - Math.max(...all[index - 1].map((cell) => cell[4])), now = measure();
            rows.forEach(({ row }, index) => { if (index) set(row, 'margin-top', `${space(before, index) - space(now, index)}px`); });
            const after = measure(), differs = after[0].some((cell, which) => Math.abs(cell[3] - before[0][which][3]) > 2) || Math.abs(box(table).height - height) * unit > 4 + rows.length * 2
                || after.some((row, index) => row.some((cell, which) => [0, 1, 2].some((side) => Math.abs(cell[side] - before[index][which][side]) > 2)));
            if (differs) changed.forEach((part, index) => { part.style.cssText = natural[index]; });
        }
        // Measured all at once before and all at once after, as each change in between would lay out the page anew.
        const wanted = [...body.querySelectorAll('h1, h2, h3, h4, h5, h6, table')].filter((part) => isBlock(part.parentElement));
        const gap = (part, before) => place(part).top - (before ? place(before).bottom : place(part.parentElement).top);
        const kept = wanted.map((part) => {
            const before = part.previousElementSibling, space = Math.max(0, parseFloat(getComputedStyle(part).marginTop) || 0);
            return { part, before, gap: gap(part, before), height: space + start(part) };
        });
        for (const one of kept) {
            one.spacer = document.createElement('div');
            one.spacer.style.cssText = `break-inside:avoid;height:${one.height}px;margin:0 0 -${one.height}px 0;padding:0;border:0;background:none;visibility:hidden`;
            one.part.before(one.spacer);
        }
        // They also keep the space above a heading from sharing the space below the paragraph before, which is put right here.
        const moved = kept.map((one) => gap(one.part, one.before) - one.gap);
        kept.forEach((one, index) => { if (moved[index] > 0) one.spacer.style.marginTop = `-${moved[index]}px`; });
        return body.innerText;
        """

    /// Rules that turn down every address a page could ask for, other than what is written into it. Without them nothing is printed.
    private static func blocksEverything() async throws -> WKContentRuleList {
        if let blocker { return blocker }
        let rules = """
            [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
             {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}},
             {"trigger": {"url-filter": "^about:"}, "action": {"type": "ignore-previous-rules"}}]
            """
        // macOS keeps the rules in a file. When it cannot be written where it belongs, another place will do.
        for folder in [AppPaths.root.appendingPathComponent("Page Rules", isDirectory: true),
                       FileManager.default.temporaryDirectory.appendingPathComponent("speedracer-rules-\(UUID().uuidString)", isDirectory: true)] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let list = try? await WKContentRuleListStore(url: folder)?.compileContentRuleList(forIdentifier: "nothing-from-outside", encodedContentRuleList: rules) {
                blocker = list
                return list
            }
        }
        throw EngineError("The PDF could not be made, because the page could not be shut off from the network first.")
    }

    // MARK: Waiting

    /// Starts something that ends in `settle`, and waits for that. Ends early when the task is cancelled.
    private func untilSettled(_ start: () -> Void) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                start()
            }
        } onCancel: {
            Task { @MainActor in self.settle(.failure(CancellationError())) }
        }
    }

    private func settle(_ result: Swift.Result<Void, Error>) {
        pending?.resume(with: result)
        pending = nil
    }

    /// Called on a thread of the printer's own. `context` is what kept this object until now.
    @objc nonisolated private func didPrint(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        guard let context else { return }
        nonisolated(unsafe) let held = context
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let maker = Unmanaged<PDFMaker>.fromOpaque(held).takeRetainedValue()
                maker.isPrinting = false
                if maker.pending == nil {
                    // Nobody waits for it any more.
                    maker.clearUp()
                } else {
                    maker.settle(success ? .success(()) : .failure(EngineError("The PDF could not be printed.")))
                }
            }
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        hasLoaded = true
        settle(.success(()))
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { settle(.failure(error)) }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { settle(.failure(error)) }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        settle(.failure(EngineError("The page could not be laid out: it brought down the part of macOS that draws web pages.")))
    }

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // The page itself, and nothing it would lead to.
        !hasLoaded && action.targetFrame?.isMainFrame == true && action.request.url?.scheme == "about" ? .allow : .cancel
    }

    // MARK: Finishing

    /// Copies the printed pages into the finished file, with page numbers and a title. What macOS writes into a printed file
    /// about who printed it does not come along.
    static func finish(_ printed: URL, title: String, numbersPages: Bool, text: String, to url: URL) throws -> Result {
        guard let source = CGPDFDocument(printed as CFURL), source.numberOfPages > 0 else { throw EngineError("The PDF came out empty.") }
        let readable = PDFDocument(url: printed)
        // The room that a design leaves under its last words can come out as a page with nothing on it.
        var pages = (1...source.numberOfPages).compactMap { number in source.page(at: number).map { (page: $0, content: readable?.page(at: number - 1)) } }
        let marked = pages.filter { !isBlank($0.page, text: $0.content?.string) }
        if !marked.isEmpty { pages = marked }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let details = [kCGPDFContextTitle: title, kCGPDFContextCreator: "SpeedRacer"] as [CFString: Any]
        guard let context = CGContext(url as CFURL, mediaBox: nil, details as CFDictionary) else {
            throw EngineError("The PDF could not be saved. Check that there is room on the disk.")
        }
        for (index, (page, content)) in pages.enumerated() {
            var box = page.getBoxRect(.mediaBox)
            context.beginPage(mediaBox: &box)
            context.drawPDFPage(page)
            // Drawing a page leaves out what can be clicked on it.
            for link in content?.annotations ?? [] {
                if let url = link.url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { context.setURL(url as CFURL, for: link.bounds) }
            }
            if numbersPages, pages.count > 1 {
                let text = NSAttributedString(string: "\(index + 1)", attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor(white: 0.45, alpha: 1)])
                let line = CTLineCreateWithAttributedString(text)
                context.textPosition = CGPoint(x: box.midX - CTLineGetTypographicBounds(line, nil, nil, nil) / 2, y: box.minY + 28)
                CTLineDraw(line, context)
            }
            context.endPage()
        }
        context.closePDF()

        guard PDFDocument(url: url)?.pageCount == pages.count else { throw EngineError("The PDF could not be saved. Check that there is room on the disk.") }
        var note: String?
        if source.numberOfPages >= mostPages {
            note = "It was cut off after \(mostPages) pages."
        } else if let readable {
            note = lost(of: text, in: readable)
        }
        return Result(pageCount: pages.count, note: note)
    }

    private static func isBlank(_ page: CGPDFPage, text: String?) -> Bool {
        guard text?.contains(where: { !$0.isWhitespace }) != true else { return false }
        let box = page.getBoxRect(.mediaBox), scale = 0.5
        let width = Int(box.width * scale), height = Int(box.height * scale)
        guard width > 0, height > 0 else { return true }
        var dots = [UInt8](repeating: 255, count: width * height)
        let isDrawn = dots.withUnsafeMutableBytes { memory in
            guard let context = CGContext(data: memory.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.minX, y: -box.minY)
            context.drawPDFPage(page)
            return true
        }
        return isDrawn && dots.allSatisfy { $0 > 250 }
    }

    /// Says so when words of a page did not make it onto paper. They are looked for one by one, since columns are read in another
    /// order from a file, and by their letters and digits, since line breaks and ligatures are the printer's own.
    ///
    /// Only Latin letters are sure to come back from a file as they went in. Those of other scripts may come back as others that look the same.
    private static func lost(of text: String, in document: PDFDocument) -> String? {
        func letters(_ text: Substring) -> String { String(text.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)) }
        let printed = document.string ?? ""
        let words = Set(printed.split(whereSeparator: \.isWhitespace).map(letters)), everything = letters(printed[...]) as NSString
        // What floats, or is placed by hand, is given as one word with what stands beside it, such as "soup$9".
        func isTwoWords(_ word: String) -> Bool { word.count <= 60 && word.indices.dropFirst().contains { words.contains(String(word[..<$0])) && words.contains(String(word[$0...])) } }
        var known: [String: Bool] = [:], lost: [String] = []
        let wanted = text.split(whereSeparator: \.isWhitespace)
        for (index, word) in wanted.enumerated() {
            let sought = letters(word), isKnown = known[sought] != nil
            if sought.isEmpty || sought.unicodeScalars.contains(where: { $0.value >= 0x250 }) { continue }
            let isThere = known[sought] ?? (words.contains(sought) || everything.range(of: sought, options: .literal).location != NSNotFound || isTwoWords(sought))
            known[sought] = isThere
            if !isThere, index >= wanted.count - 5 { return "Its last words were not found in the file. Check that the end is there." }
            // A long word may be spread over the lines of a narrow column, with other columns read in between.
            if !isThere, !isKnown, sought.count <= 20 { lost.append(word.trimmingCharacters(in: .punctuationCharacters)) }
        }
        guard !lost.isEmpty else { return nil }
        let some = ListFormatter.localizedString(byJoining: lost.prefix(3).map { "“\($0)”" })
        return (lost.count <= 3 ? "Not found in the file: \(some)." : "\(lost.count) words were not found in the file, such as \(some).") + " Check whether something was cut off."
    }
}
