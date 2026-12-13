import MarkdownUI
import XCTest

@testable import Dayflow

final class ChatMarkdownRenderingTests: XCTestCase {
  func testCompactLabelsRenderAsStrongTextInsideListItems() {
    let source = "- **学习与工具：**了解新工具。\n- **项目进展:**已完成 **评审**。"
    let html = MarkdownContent.chatReply(source).renderHTML()

    XCTAssertTrue(html.contains("<li><strong>学习与工具</strong>：了解新工具。</li>"))
    XCTAssertTrue(html.contains("<li><strong>项目进展</strong>:已完成 <strong>评审</strong>。</li>"))
  }

  func testLiteralMarkdownSurvivesAlongsideARepairedLabel() {
    let literal = #"""
      `**示例：**正文` and \*\*示例：\*\*正文

      ~~~markdown
      - **示例：**正文
      ~~~

          **示例：**正文

      [文档](https://example.com/**示例：**正文)
      """#
    XCTAssertEqual(
      MarkdownContent.chatReply("**标题：**正文\n\n" + literal),
      MarkdownContent("**标题**：正文\n\n" + literal))
  }

  func testLabelsPreserveOrderedListsAndTables() {
    let source = """
      1. **「工具」：**查看文档

      | 项目 | 进展 |
      | --- | --- |
      | A | **状态：**完成 |
      """
    let html = MarkdownContent.chatReply(source).renderHTML()
    XCTAssertTrue(html.contains("<ol>"))
    XCTAssertTrue(html.contains("<li><strong>「工具」</strong>：查看文档</li>"))
    XCTAssertTrue(html.contains("<table>"))
    XCTAssertTrue(html.contains("<strong>状态</strong>：完成"))
  }

  func testValidMarkdownAndUnfinishedStreamingLabelsKeepTheirMeaning() {
    let source = "- **计划：** 明天\n- **Notes:** tomorrow\n- **进度**：完成"
    XCTAssertEqual(MarkdownContent.chatReply(source), MarkdownContent(source))

    let label = "- **计划：**"
    for length in 1...label.count {
      let partial = String(label.prefix(length))
      XCTAssertEqual(MarkdownContent.chatReply(partial), MarkdownContent(partial))
    }
    XCTAssertEqual(MarkdownContent.chatReply(label + "明"), MarkdownContent("- **计划**：明"))
  }
}
