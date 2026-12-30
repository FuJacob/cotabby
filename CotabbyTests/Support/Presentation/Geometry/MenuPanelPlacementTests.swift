import XCTest
@testable import Cotabby

final class MenuPanelPlacementTests: XCTestCase {
    private let size = CGSize(width: 300, height: 360)
    private let main = CGRect(x: 0, y: 60, width: 1512, height: 889)

    func test_hangsFromTheIcon_withLeftEdgesAligned() {
        let frame = place(icon: CGRect(x: 900, y: 949, width: 34, height: 33), in: main)
        XCTAssertEqual(frame, CGRect(x: 900, y: 949 - 5 - 360, width: 300, height: 360))
    }

    func test_staysInsideTheRightEdge() {
        XCTAssertEqual(place(icon: CGRect(x: 1470, y: 949, width: 34, height: 33), in: main).maxX, 1512 - 8)
    }

    func test_aSecondScreenToTheLeft_keepsTheMenuOnThatScreen() {
        let left = CGRect(x: -1920, y: 200, width: 1920, height: 1055)
        let frame = place(icon: CGRect(x: -40, y: 1255, width: 34, height: 24), in: left)
        XCTAssertEqual(frame.maxX, -8)
        XCTAssertEqual(frame.maxY, 1250)
        XCTAssertEqual(place(icon: CGRect(x: -1925, y: 1255, width: 34, height: 24), in: left).minX, -1912)
    }

    /// In full screen the visible frame includes the strip the menu bar slides into.
    func test_fullScreen_stillOpensBelowTheIcon() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        XCTAssertEqual(place(icon: CGRect(x: 900, y: 949, width: 34, height: 33), in: screen).maxY, 944)
    }

    // MARK: - Which screen, and where the icon is on it

    private let lower = CGRect(x: 0, y: 0, width: 1512, height: 982)
    /// Listed first and offset, so picking it by mistake would show.
    private let upper = CGRect(x: -400, y: 982, width: 1920, height: 1080)

    func test_aSettledIcon_keepsItsFrameWhereverItWasClicked() {
        let icon = icon(y: 982 - 24)
        for x in [901.0, 917, 933] as [CGFloat] { assertPlace(icon, click: CGPoint(x: x, y: 970), is: icon, on: 1) }
        assertPlace(icon, click: nil, is: icon, on: 1)
        assertPlace(icon, click: CGPoint(x: 700, y: 500), is: icon, on: 1, "The pointer moved on")
        assertPlace(icon, click: CGPoint(x: 917, y: 982), is: icon, on: 1, "Pushed against the top edge")
    }

    func test_anIconStillSlidingIn_isPlacedWhereItSettles() {
        for y in [982.0 - 4, 982 - 20] as [CGFloat] {
            assertPlace(icon(y: y), click: CGPoint(x: 903, y: 980), is: icon(y: 982 - 24), on: 1)
            assertPlace(icon(y: y), click: nil, is: icon(y: 982 - 24), on: 1)
        }
    }

    func test_clickingTheUpperDisplaysCopy_whileTheIconIsParkedAboveTheLowerOne() {
        let copy = icon(x: 283, y: upper.maxY - 24)
        for y in [982.0, 982 - 4, 982 - 24] as [CGFloat] {
            assertPlace(icon(y: y), click: CGPoint(x: 300, y: upper.maxY - 5), is: copy, on: 0)
        }
    }

    func test_aPointerThatSlippedBelowTheMenuBar_stillNamesTheClickedDisplay() {
        let copy = icon(x: 283, y: upper.maxY - 24)
        let click = CGPoint(x: 300, y: upper.maxY - 60)
        assertPlace(icon(x: 9000, y: 0), click: click, is: copy, on: 0, "Reported on no screen")
        assertPlace(icon(y: 982), click: click, is: copy, on: 0, "Parked above the lower display")
        assertPlace(icon(y: 982 - 24), click: click, is: copy, on: 0, "Settled on the lower display")
    }

    func test_anIconOnNoScreen_hasNoPlace() {
        XCTAssertNil(MenuPanelPlacement.iconPlace(
            icon: icon(x: 9000, y: 0), click: nil, screens: [upper, lower], menuBarHeight: 24
        ))
    }

    private func icon(x: CGFloat = 900, y: CGFloat) -> CGRect { CGRect(x: x, y: y, width: 34, height: 24) }

    private func assertPlace(
        _ icon: CGRect, click: CGPoint?, is expected: CGRect, on screen: Int, _ message: String = "", line: UInt = #line
    ) {
        let place = MenuPanelPlacement.iconPlace(
            icon: icon, click: click, screens: [upper, lower], menuBarHeight: 24
        )
        XCTAssertEqual(place?.icon, expected, message, line: line)
        XCTAssertEqual(place?.screenIndex, screen, message, line: line)
    }

    private func place(icon: CGRect, in visibleFrame: CGRect) -> CGRect {
        MenuPanelPlacement.frame(size: size, icon: icon, visibleFrame: visibleFrame)
    }
}
