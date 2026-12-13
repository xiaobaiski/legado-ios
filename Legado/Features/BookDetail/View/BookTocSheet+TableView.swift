import SwiftUI
import UIKit

struct TocScrollCommand: Equatable {
    enum Target: Equatable {
        case currentChapter
        case top
        case bottom
    }

    let id = UUID()
    let target: Target
    let animated: Bool
}

/// 原生 UIKit 目录列表（固定 48pt 行高 + viewDidLayoutSubviews 自动精准居中定位当前章节，彻底规避 SwiftUI List 跳回顶部问题）
struct TocChapterTableView: UIViewControllerRepresentable {
    let chapters: [Chapter]
    let tocRevision: Int
    let currentChapterIndex: Int
    let scrollCommand: TocScrollCommand?
    let onSelectChapter: (Chapter) -> Void

    func makeUIViewController(context _: Context) -> TocTableViewController {
        TocTableViewController(
            chapters: chapters,
            tocRevision: tocRevision,
            currentChapterIndex: currentChapterIndex,
            onSelectChapter: onSelectChapter)
    }

    func updateUIViewController(_ uiViewController: TocTableViewController, context _: Context) {
        uiViewController.applyUpdate(
            chapters: chapters,
            tocRevision: tocRevision,
            currentChapterIndex: currentChapterIndex,
            scrollCommand: scrollCommand,
            onSelectChapter: onSelectChapter)
    }
}

final class TocTableViewController: UITableViewController {
    private static let cellReuseId = "TocChapterCell"

    private var chapters: [Chapter]
    private var currentChapterIndex: Int
    private var onSelectChapter: (Chapter) -> Void
    private var lastCommandId: UUID?
    private var didInitialScroll = false
    private var hasUserScrolled = false
    private var lastTocRevision: Int
    private var lastCurrentChapterIndex: Int

    init(
        chapters: [Chapter],
        tocRevision: Int,
        currentChapterIndex: Int,
        onSelectChapter: @escaping (Chapter) -> Void) {
        self.chapters = chapters
        self.lastTocRevision = tocRevision
        self.currentChapterIndex = currentChapterIndex
        self.lastCurrentChapterIndex = currentChapterIndex
        self.onSelectChapter = onSelectChapter
        super.init(style: .plain)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        tableView.backgroundColor = .clear
        tableView.rowHeight = 48
        tableView.estimatedRowHeight = 48
        tableView.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        tableView.register(TocChapterCell.self, forCellReuseIdentifier: Self.cellReuseId)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !didInitialScroll, tableView.bounds.height > 40, !chapters.isEmpty else { return }
        didInitialScroll = true
        scrollToTarget(.currentChapter, animated: false)
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.hasUserScrolled else { return }
            self.scrollToTarget(.currentChapter, animated: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, !self.hasUserScrolled else { return }
            self.scrollToTarget(.currentChapter, animated: false)
        }
    }

    override func scrollViewWillBeginDragging(_: UIScrollView) {
        hasUserScrolled = true
    }

    func applyUpdate(
        chapters: [Chapter],
        tocRevision: Int,
        currentChapterIndex: Int,
        scrollCommand: TocScrollCommand?,
        onSelectChapter: @escaping (Chapter) -> Void) {
        self.onSelectChapter = onSelectChapter
        let revisionChanged = tocRevision != lastTocRevision || chapters.count != self.chapters.count
        let activeIndexChanged = currentChapterIndex != lastCurrentChapterIndex
        self.chapters = chapters
        self.currentChapterIndex = currentChapterIndex

        if revisionChanged {
            lastTocRevision = tocRevision
            lastCurrentChapterIndex = currentChapterIndex
            tableView.reloadData()
            if !didInitialScroll && tableView.bounds.height > 40 {
                didInitialScroll = true
                scrollToTarget(.currentChapter, animated: false)
            }
        } else if activeIndexChanged {
            lastCurrentChapterIndex = currentChapterIndex
            if let visible = tableView.indexPathsForVisibleRows, !visible.isEmpty {
                tableView.reloadRows(at: visible, with: .none)
            }
        }

        if let command = scrollCommand, command.id != lastCommandId {
            lastCommandId = command.id
            hasUserScrolled = true
            scrollToTarget(command.target, animated: command.animated)
        }
    }

    private func scrollToTarget(_ target: TocScrollCommand.Target, animated: Bool) {
        let total = tableView.numberOfRows(inSection: 0)
        guard total > 0 else { return }

        let targetRow: Int
        let position: UITableView.ScrollPosition
        switch target {
        case .currentChapter:
            guard let matchedRow = chapters.firstIndex(where: { $0.index == currentChapterIndex }) else {
                return
            }
            targetRow = matchedRow
            position = .middle

        case .top:
            targetRow = 0
            position = .top

        case .bottom:
            targetRow = total - 1
            position = .bottom
        }

        guard targetRow >= 0, targetRow < total else { return }
        tableView.scrollToRow(at: IndexPath(row: targetRow, section: 0), at: position, animated: animated)
    }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        chapters.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: Self.cellReuseId,
            for: indexPath) as? TocChapterCell else {
            return UITableViewCell()
        }
        let chapter = chapters[indexPath.row]
        let isCurrent = chapter.index == currentChapterIndex
        cell.configure(chapter: chapter, isCurrent: isCurrent)
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < chapters.count else { return }
        onSelectChapter(chapters[indexPath.row])
    }
}

private final class TocChapterCell: UITableViewCell {
    private let indexLabel = UILabel()
    private let titleLabel = UILabel()
    private let badgeLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        indexLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        indexLabel.setContentHuggingPriority(.required, for: .horizontal)
        indexLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        badgeLabel.text = "当前"
        badgeLabel.font = .systemFont(ofSize: 11, weight: .bold)
        badgeLabel.textAlignment = .center
        badgeLabel.layer.cornerRadius = 9
        badgeLabel.layer.masksToBounds = true
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let stack = UIStackView(arrangedSubviews: [indexLabel, titleLabel, badgeLabel])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            indexLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 38),
            badgeLabel.widthAnchor.constraint(equalToConstant: 40),
            badgeLabel.heightAnchor.constraint(equalToConstant: 20),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    func configure(chapter: Chapter, isCurrent: Bool) {
        indexLabel.text = "\(chapter.index + 1)."
        titleLabel.text = chapter.title
        if isCurrent {
            indexLabel.textColor = tintColor
            titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
            titleLabel.textColor = tintColor
            badgeLabel.isHidden = false
            badgeLabel.textColor = tintColor
            badgeLabel.backgroundColor = tintColor.withAlphaComponent(0.16)
            backgroundColor = tintColor.withAlphaComponent(0.10)
        } else {
            indexLabel.textColor = .secondaryLabel
            titleLabel.font = .systemFont(ofSize: 16, weight: .regular)
            titleLabel.textColor = .label
            badgeLabel.isHidden = true
            backgroundColor = .clear
        }
    }
}
