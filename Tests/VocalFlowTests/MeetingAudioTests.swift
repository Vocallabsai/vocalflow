import AVFoundation
import CoreAudio
import XCTest
@testable import VocalFlow

/// The other side of a real call (2026-12-19) reached Deepgram ~9% fast: the MacBook Air's speakers
/// run at 44.1 kHz, and the system-audio tap's samples were read as the tap's 48 kHz.
final class MeetingAudioTests: XCTestCase {
    private func tapFormat(rate: Double) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                                    mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                                    mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                    mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    }

    func testSystemAudioIsReadAtTheCaptureDevicesRate() throws {
        guard #available(macOS 14.2, *) else { throw XCTSkip("system audio needs macOS 14.2") }
        let tap = tapFormat(rate: 48_000)
        let io = SystemAudioCapture.ioFormat(tap: tap, deviceRate: 44_100)
        XCTAssertEqual(io.mSampleRate, 44_100)
        // Only the rate changes: the samples' layout is the tap's.
        XCTAssertEqual(io.mFormatID, tap.mFormatID)
        XCTAssertEqual(io.mFormatFlags, tap.mFormatFlags)
        XCTAssertEqual(io.mBytesPerFrame, tap.mBytesPerFrame)
        XCTAssertEqual(io.mChannelsPerFrame, tap.mChannelsPerFrame)
    }

    func testTheTapsRateIsKeptWhenTheDevicesIsUnknown() throws {
        guard #available(macOS 14.2, *) else { throw XCTSkip("system audio needs macOS 14.2") }
        XCTAssertEqual(SystemAudioCapture.ioFormat(tap: tapFormat(rate: 48_000), deviceRate: 0).mSampleRate, 48_000)
    }

    func testTheTallyCountsSecondsOfAudio() {
        let tally = AudioTally()
        tally.add(mic: 16_000)
        tally.add(mic: 8_000)
        tally.add(system: 16_000)
        XCTAssertEqual(tally.seconds.mic, 1.5, accuracy: 0.0001)
        XCTAssertEqual(tally.seconds.system, 1.0, accuracy: 0.0001)
    }

    func testTheAudioCheckFlagsAWrongSampleRate() throws {
        // That call: 252.8 s recorded; 44.1 kHz read as 48 kHz gives ~232 s of audio.
        let off = try XCTUnwrap(AudioTally.drift(audio: 252.8 * 44.1 / 48, wall: 252.8))
        XCTAssertEqual(off, 0.081, accuracy: 0.001)
        XCTAssertLessThan(try XCTUnwrap(AudioTally.drift(audio: 252.1, wall: 252.8)), 0.03)
        XCTAssertNil(AudioTally.drift(audio: 9, wall: 10), "too short to tell")
        XCTAssertNil(AudioTally.drift(audio: 0, wall: 120), "no audio at all")
    }
}
