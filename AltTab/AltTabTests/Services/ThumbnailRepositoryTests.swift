import XCTest
@testable import AltTab

final class ThumbnailRepositoryTests: XCTestCase {
    var repo: ThumbnailRepository!

    override func setUp() {
        super.setUp()
        repo = ThumbnailRepository()
    }

    func testStore_andRetrieve() {
        let image = NSImage(size: NSSize(width: 10, height: 10))
        let id: CGWindowID = 42
        repo.store(thumbnail: image, for: id)
        XCTAssertNotNil(repo.thumbnail(for: id))
    }

    func testThumbnail_missingID_returnsNil() {
        XCTAssertNil(repo.thumbnail(for: 999))
    }

    func testClearAll_removesAll() {
        let image = NSImage(size: NSSize(width: 10, height: 10))
        repo.store(thumbnail: image, for: 1)
        repo.store(thumbnail: image, for: 2)
        repo.clearAll()
        XCTAssertNil(repo.thumbnail(for: 1))
        XCTAssertNil(repo.thumbnail(for: 2))
    }

    func testStore_overwritesExisting() {
        let img1 = NSImage(size: NSSize(width: 10, height: 10))
        let img2 = NSImage(size: NSSize(width: 20, height: 20))
        repo.store(thumbnail: img1, for: 1)
        repo.store(thumbnail: img2, for: 1)
        let retrieved = repo.thumbnail(for: 1)
        XCTAssertNotNil(retrieved)
        // Default NSCache has no count/cost limit, so the second store must win.
        XCTAssertTrue(retrieved === img2, "second store should replace the first")
        XCTAssertEqual(retrieved?.size.width, 20)
    }

    func testBeginGeneration_evictsOthers() {
        let repo = ThumbnailRepository()
        let image = NSImage(size: NSSize(width: 1, height: 1))
        repo.store(thumbnail: image, for: 1)
        repo.store(thumbnail: image, for: 2)
        repo.store(thumbnail: image, for: 3)

        _ = repo.beginGeneration(keeping: [2, 7])

        XCTAssertNil(repo.thumbnail(for: 1))
        XCTAssertNotNil(repo.thumbnail(for: 2))
        XCTAssertNil(repo.thumbnail(for: 3))

        _ = repo.beginGeneration(keeping: [])
        XCTAssertNil(repo.thumbnail(for: 2))
    }

    // MARK: - Codex F2: generations

    func testStoreWithStaleGeneration_isRejected() {
        let repo = ThumbnailRepository()
        let old = NSImage(size: NSSize(width: 1, height: 1))
        let new = NSImage(size: NSSize(width: 2, height: 2))
        let first = repo.beginGeneration(keeping: [1, 2])
        let second = repo.beginGeneration(keeping: [2])        // window 1 closed in between

        XCTAssertTrue(repo.store([2: new], generation: second))
        XCTAssertFalse(repo.store([1: old, 2: old], generation: first), "older capture finishing last")

        XCTAssertNil(repo.thumbnail(for: 1), "evicted window not re-inserted")
        XCTAssertTrue(repo.thumbnail(for: 2) === new, "newer image not overwritten")
    }

    func testStoreWithCurrentGeneration_isAccepted() {
        let repo = ThumbnailRepository()
        let image = NSImage(size: NSSize(width: 1, height: 1))
        let generation = repo.beginGeneration(keeping: [5])
        XCTAssertTrue(repo.store([5: image], generation: generation))
        XCTAssertTrue(repo.thumbnail(for: 5) === image)
    }

    func testGenerationsAreAtomicUnderConcurrency() {
        let repo = ThumbnailRepository()
        let image = NSImage(size: NSSize(width: 1, height: 1))
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            let generation = repo.beginGeneration(keeping: [CGWindowID(i % 7)])
            repo.store([CGWindowID(i % 7): image], generation: generation)
        }
        let last = repo.beginGeneration(keeping: [3])
        XCTAssertTrue(repo.store([3: image], generation: last))
        XCTAssertNil(repo.thumbnail(for: 4))
    }
}
