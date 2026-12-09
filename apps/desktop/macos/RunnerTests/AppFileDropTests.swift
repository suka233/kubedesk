import Cocoa
import XCTest

// Compiled with AppFileDrop.swift as a standalone XCTest bundle.
final class AppFileDropTests: XCTestCase {
  private func directory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    addTeardownBlock { try FileManager.default.removeItem(at: directory) }
    return directory
  }

  private func fulfill(_ file: AppFilePromises.File, source: URL, destination: URL) -> Error? {
    let written = expectation(description: "promise replied")
    let drag = AppFilePromises(
      files: [file], requestPath: { name, reply in
        XCTAssertEqual(name, file.name)
        reply(source.path)
      }, finished: { _ in })
    let provider = NSFilePromiseProvider(fileType: file.type.identifier, delegate: drag)
    provider.userInfo = file.name
    XCTAssertEqual(drag.filePromiseProvider(provider, fileNameForType: file.type.identifier), file.name)
    var failure: Error?
    drag.filePromiseProvider(provider, writePromiseTo: destination) { error in
      failure = error
      written.fulfill()
    }
    wait(for: [written], timeout: 5)
    return failure
  }

  func testFolderPromisePreservesContentsAndRemovesTemporaryStaging() throws {
    let source = try directory()
    let target = try directory()
    let content = Data([1, 17, 63])
    try content.write(to: source.appendingPathComponent("note.txt"))
    let output = target.appendingPathComponent("documents", isDirectory: true)

    XCTAssertNil(fulfill(.init(name: "documents", directory: true), source: source, destination: output))
    XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("note.txt")), content)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), ["documents"])
  }

  func testFailedPromiseLeavesAnExistingDestinationUntouched() throws {
    let source = try directory().appendingPathComponent("note.txt")
    try Data([42]).write(to: source)
    let target = try directory()
    let output = target.appendingPathComponent("note.txt")
    let initial = Data([17])
    try initial.write(to: output)

    XCTAssertNotNil(fulfill(.init(name: "note.txt", directory: false), source: source, destination: output))
    XCTAssertEqual(try Data(contentsOf: output), initial)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), ["note.txt"])
  }
}
