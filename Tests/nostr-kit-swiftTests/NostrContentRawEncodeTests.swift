import Testing
import Foundation
import RAW
import RAW_base64
import RAW_ed25519
import RAW_dh25519
import nostr_kit_swift

// `Encoded` is defined in both RAW_base64 and nostr_kit_swift; pin the
// scalar namespace the @NostrContent macro expects.
typealias Encoded = nostr_kit_swift.Encoded

/// Reproduction of the @NostrContent dest-encode infinite recursion
/// (rawdog default ↔ nostr-kit RAWExtension default) when a content struct
/// is encoded through a generic `RAW_encodable` path.
///
/// The macro generates `RAW_encode(count:)` and the byte-pointer
/// `RAW_encode(dest:)`, but NOT the raw-pointer requirement form — so the
/// generic call site resolves to rawdog's default byte form, which calls the
/// raw requirement, whose nostr-kit default calls the byte default again.
/// The fix: the macro must also generate the raw-pointer form.
@NostrContent
struct RawEncodeMini: Sendable, Equatable, Hashable {
	public var memberId: Encoded.String?
}

extension RawEncodeMini: NOSTR_event_content {}
extension RawEncodeParty: NOSTR_event_content {}

@NostrContent
struct RawEncodeParty: Sendable, Equatable, Hashable {
	public var action: Encoded.String
	public var players: [RawEncodeMini]
}

@Suite("NostrContent raw-pointer encode", .serialized)
struct NostrContentRawEncodeTests {

	private func genericRoundTrip<T: RAW_encodable & RAW_decodable & Equatable>(_ value: T, count: Int) throws {
		var encodeCount = 0
		value.RAW_encode(count: &encodeCount)
		#expect(encodeCount == count)
		let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(encodeCount, 1), alignment: 16)
		defer { buffer.deallocate() }
		let end = value.RAW_encode(dest: buffer.assumingMemoryBound(to: UInt8.self))
		let written = end - buffer.assumingMemoryBound(to: UInt8.self)
		#expect(written == encodeCount)
		let decoded = try #require(T(RAW_decode: UnsafeRawBufferPointer(start: buffer, count: encodeCount)))
		#expect(decoded == value)
	}

	@Test
	func miniWithNilOptionalRoundTripsThroughGenericPath() throws {
		try genericRoundTrip(RawEncodeMini(memberId: nil), count: 1)
	}

	@Test
	func miniWithSetOptionalRoundTripsThroughGenericPath() throws {
		try genericRoundTrip(RawEncodeMini(memberId: Encoded.String("x")), count: 6)
	}

	@Test
	func nestedContentArrayRoundTripsThroughGenericPath() throws {
		let party = RawEncodeParty(action: Encoded.String("book"), players: [RawEncodeMini(memberId: Encoded.String("a")), RawEncodeMini(memberId: nil)])
		// 4-byte array length + presence/length-prefixed members; assert the
		// round trip and that the count covers the payload, not exact bytes.
		var count = 0
		party.RAW_encode(count: &count)
		#expect(count > 4 + 6 + 1 + 1)
		let buffer = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 16)
		defer { buffer.deallocate() }
		let end = party.RAW_encode(dest: buffer.assumingMemoryBound(to: UInt8.self))
		#expect(end - buffer.assumingMemoryBound(to: UInt8.self) == count)
		let decoded = try #require(RawEncodeParty(RAW_decode: UnsafeRawBufferPointer(start: buffer, count: count)))
		#expect(decoded == party)
		#expect(decoded.players[0].memberId.flatMap { String($0) } == "a")
		#expect(decoded.players[1].memberId == nil)
	}

	@Test
	func signedEventWithStructuredContentVerifies() throws {
		// The full publish path: structured content inside a signed event.
		let keyBytes = try RAW_base64.decode("8DFnI7tPWLl4WmuEp4T5KVuKMW6iyjRdTb3IVaDe+kI=")
		let privateKey = try #require(keyBytes.withUnsafeBytes { MemoryGuarded<RAW_dh25519.PrivateKey>(RAW_decode: UnsafeRawBufferPointer($0)) })
		let (publicKey, signingKey) = try RAW_ed25519.generateKeys(secretKey: privateKey)
		let event = try UnsignedEvent(
			publicKey: publicKey,
			tags: [],
			application: NOSTR_application(RAW_native: 1),
			kind: NOSTR_kind(RAW_native: 80_001),
			content: RawEncodeMini(memberId: Encoded.String("uid-1"))
		)
		let signed = try event.sign(as: signingKey)
		#expect(signed.isValidSignature())
		// The content's static type is concrete here, so the byte-form call
		// dispatches the generated encoder; this is the path the event
		// encoder itself uses on the wire.
		var count = 0
		signed.unsignedEvent.content.RAW_encode(count: &count)
		let buf = UnsafeMutableRawPointer.allocate(byteCount: max(count, 1), alignment: 16)
		defer { buf.deallocate() }
		_ = signed.unsignedEvent.content.RAW_encode(dest: buf.assumingMemoryBound(to: UInt8.self))
		let decoded = RawEncodeMini(RAW_decode: UnsafeRawBufferPointer(start: buf, count: count))
		#expect(decoded == RawEncodeMini(memberId: Encoded.String("uid-1")))
	}
}
