import Foundation
import os.lock

/// Producer-agnostic media ingress. Artwork and its event-derived color share
/// one generation; playback, seven-field properties, and timeline each advance
/// their own generation because any channel can change without replacing art.
nonisolated final class SystemMediaSnapshotStore: @unchecked Sendable {
    struct Snapshot: Equatable, Codable, Sendable {
        struct Timeline: Equatable, Codable, Sendable {
            let position: Double
            let duration: Double
        }

        struct Properties: Equatable, Codable, Sendable {
            let title: String
            let artist: String
            let subTitle: String
            let albumTitle: String
            let albumArtist: String
            let genres: String
            let contentType: String
        }

        var current: Data?
        fileprivate(set) var primaryColor: SIMD3<Double>?
        fileprivate(set) var secondaryColor: SIMD3<Double>?
        fileprivate(set) var tertiaryColor: SIMD3<Double>?
        fileprivate(set) var textColor: SIMD3<Double>?
        fileprivate(set) var highContrastColor: SIMD3<Double>?
        fileprivate(set) var generation: UInt64
        fileprivate(set) var playbackState: Int?
        fileprivate(set) var playbackGeneration: UInt64
        fileprivate(set) var properties: Properties?
        fileprivate(set) var propertiesGeneration: UInt64
        fileprivate(set) var timeline: Timeline?
        fileprivate(set) var timelineGeneration: UInt64

        init(
            current: Data?,
            primaryColor: SIMD3<Double>? = nil,
            secondaryColor: SIMD3<Double>?,
            tertiaryColor: SIMD3<Double>? = nil,
            textColor: SIMD3<Double>? = nil,
            highContrastColor: SIMD3<Double>? = nil,
            generation: UInt64,
            playbackState: Int?,
            playbackGeneration: UInt64,
            properties: Properties? = nil,
            propertiesGeneration: UInt64 = 0,
            timeline: Timeline? = nil,
            timelineGeneration: UInt64 = 0
        ) {
            self.current = current
            self.primaryColor = primaryColor
            self.secondaryColor = secondaryColor
            self.tertiaryColor = tertiaryColor
            self.textColor = textColor
            self.highContrastColor = highContrastColor
            self.generation = generation
            self.playbackState = playbackState
            self.playbackGeneration = playbackGeneration
            self.properties = properties
            self.propertiesGeneration = propertiesGeneration
            self.timeline = timeline
            self.timelineGeneration = timelineGeneration
        }

        static let empty = Snapshot(
            current: nil,
            primaryColor: nil,
            secondaryColor: nil,
            generation: 0,
            playbackState: nil,
            playbackGeneration: 0
        )
    }

    static let shared = SystemMediaSnapshotStore()
    nonisolated static let maximumEncodedByteCount = 16 * 1_024 * 1_024
    nonisolated static let maximumMediaPropertyUTF8ByteCount = 4 * 1_024

    private var lock = os_unfair_lock_s()
    private var snapshot = Snapshot.empty

    init() {}

    /// IPC consumers commit values, never a remote process's generation clock.
    /// Optional fields remain optional and a clear cannot retain old artwork.
    @discardableResult
    func replaceSystemSnapshot(_ value: Snapshot) -> Bool {
        commitSession(
            artwork: value.current, properties: value.properties,
            playbackState: value.playbackState, timeline: value.timeline,
            primaryColor: value.primaryColor, secondaryColor: value.secondaryColor,
            tertiaryColor: value.tertiaryColor, textColor: value.textColor,
            highContrastColor: value.highContrastColor, zeroColorsWithoutArtwork: false
        )
    }

    func latest() -> Snapshot {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return snapshot
    }

    @discardableResult
    func publish(
        _ encodedImage: Data,
        primaryColor: SIMD3<Double>? = nil,
        secondaryColor: SIMD3<Double>? = nil,
        tertiaryColor: SIMD3<Double>? = nil,
        textColor: SIMD3<Double>? = nil,
        highContrastColor: SIMD3<Double>? = nil
    ) -> Bool {
        guard !encodedImage.isEmpty,
              encodedImage.count <= Self.maximumEncodedByteCount,
              Self.isValidPalette(primaryColor, secondaryColor, tertiaryColor, textColor, highContrastColor)
        else { return false }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard snapshot.current != encodedImage
                || snapshot.primaryColor != primaryColor
                || snapshot.secondaryColor != secondaryColor
                || snapshot.tertiaryColor != tertiaryColor
                || snapshot.textColor != textColor
                || snapshot.highContrastColor != highContrastColor else {
            return true
        }
        guard snapshot.generation < .max else { return false }
        snapshot.current = encodedImage
        snapshot.primaryColor = primaryColor
        snapshot.secondaryColor = secondaryColor
        snapshot.tertiaryColor = tertiaryColor
        snapshot.textColor = textColor
        snapshot.highContrastColor = highContrastColor
        snapshot.generation += 1
        return true
    }

    @discardableResult
    func publishPlaybackState(_ state: Int) -> Bool {
        guard (0...2).contains(state) else { return false }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard snapshot.playbackState != state else { return true }
        guard snapshot.playbackGeneration < .max else { return false }
        snapshot.playbackState = state
        snapshot.playbackGeneration += 1
        return true
    }

    @discardableResult
    func publishMediaProperties(
        title: String,
        artist: String,
        subTitle: String = "",
        albumTitle: String = "",
        albumArtist: String = "",
        genres: String = "",
        contentType: String = ""
    ) -> Bool {
        let properties = Snapshot.Properties(
            title: title,
            artist: artist,
            subTitle: subTitle,
            albumTitle: albumTitle,
            albumArtist: albumArtist,
            genres: genres,
            contentType: contentType
        )
        guard Self.isValidProperties(properties) else { return false }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard snapshot.properties != properties else { return true }
        guard snapshot.propertiesGeneration < .max else { return false }
        snapshot.properties = properties
        snapshot.propertiesGeneration += 1
        return true
    }

    /// Publishes the player position and total duration as one generation.
    /// Position is deliberately not constrained to duration because producers
    /// can report an advancing position before a duration refresh arrives.
    @discardableResult
    func publishMediaTimeline(position: Double, duration: Double) -> Bool {
        let timeline = Snapshot.Timeline(position: position, duration: duration)
        guard Self.isValidTimeline(timeline) else { return false }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard snapshot.timeline != timeline else { return true }
        guard snapshot.timelineGeneration < .max else { return false }
        snapshot.timeline = timeline
        snapshot.timelineGeneration += 1
        return true
    }

    /// Replaces one producer session under the same lock used by frame readers.
    /// Nil means an explicit empty field, including a missing artwork; callers
    /// must reject stale asynchronous responses before invoking this method.
    @discardableResult
    func publishMediaSession(
        artwork: Data?,
        properties: Snapshot.Properties,
        playbackState: Int,
        timeline: Snapshot.Timeline,
        primaryColor: SIMD3<Double>? = nil,
        secondaryColor: SIMD3<Double>? = nil,
        tertiaryColor: SIMD3<Double>? = nil,
        textColor: SIMD3<Double>? = nil,
        highContrastColor: SIMD3<Double>? = nil
    ) -> Bool {
        commitSession(
            artwork: artwork, properties: properties, playbackState: playbackState, timeline: timeline,
            primaryColor: primaryColor, secondaryColor: secondaryColor,
            tertiaryColor: tertiaryColor, textColor: textColor,
            highContrastColor: highContrastColor, zeroColorsWithoutArtwork: true
        )
    }

    private func commitSession(
        artwork: Data?,
        properties: Snapshot.Properties?,
        playbackState: Int?,
        timeline: Snapshot.Timeline?,
        primaryColor: SIMD3<Double>?,
        secondaryColor: SIMD3<Double>?,
        tertiaryColor: SIMD3<Double>?,
        textColor: SIMD3<Double>?,
        highContrastColor: SIMD3<Double>?,
        zeroColorsWithoutArtwork: Bool
    ) -> Bool {
        guard artwork.map({ !$0.isEmpty && $0.count <= Self.maximumEncodedByteCount }) != false,
              properties.map(Self.isValidProperties) != false,
              playbackState.map({ (0...2).contains($0) }) != false,
              timeline.map(Self.isValidTimeline) != false,
              Self.isValidPalette(primaryColor, secondaryColor, tertiaryColor, textColor, highContrastColor)
        else { return false }
        // An IPC snapshot can carry a palette before its chunks arrive.
        // A local session without artwork clears its palette, after validation.
        let clearColors = zeroColorsWithoutArtwork && artwork == nil
        let primary = clearColors ? .zero : primaryColor
        let secondary = clearColors ? .zero : secondaryColor
        let tertiary = clearColors ? .zero : tertiaryColor
        let text = clearColors ? .zero : textColor
        let contrast = clearColors ? .zero : highContrastColor
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let artChanged = snapshot.current != artwork
            || snapshot.primaryColor != primary
            || snapshot.secondaryColor != secondary
            || snapshot.tertiaryColor != tertiary
            || snapshot.textColor != text
            || snapshot.highContrastColor != contrast
        let propertiesChanged = snapshot.properties != properties
        let playbackChanged = snapshot.playbackState != playbackState
        let timelineChanged = snapshot.timeline != timeline
        guard (!artChanged || snapshot.generation < .max),
              (!propertiesChanged || snapshot.propertiesGeneration < .max),
              (!playbackChanged || snapshot.playbackGeneration < .max),
              (!timelineChanged || snapshot.timelineGeneration < .max) else { return false }
        snapshot = Snapshot(
            current: artwork,
            primaryColor: primary, secondaryColor: secondary,
            tertiaryColor: tertiary, textColor: text,
            highContrastColor: contrast,
            generation: snapshot.generation + (artChanged ? 1 : 0),
            playbackState: playbackState,
            playbackGeneration: snapshot.playbackGeneration + (playbackChanged ? 1 : 0),
            properties: properties,
            propertiesGeneration: snapshot.propertiesGeneration + (propertiesChanged ? 1 : 0),
            timeline: timeline,
            timelineGeneration: snapshot.timelineGeneration + (timelineChanged ? 1 : 0)
        )
        return true
    }

    @discardableResult
    func clearMediaSession() -> Bool {
        publishMediaSession(
            artwork: nil,
            properties: .init(title: "", artist: "", subTitle: "", albumTitle: "",
                              albumArtist: "", genres: "", contentType: ""),
            playbackState: 0, timeline: .init(position: 0, duration: 0)
        )
    }

    func clear() {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard snapshot.current != nil, snapshot.generation < .max else { return }
        snapshot.current = nil
        snapshot.primaryColor = .zero
        snapshot.secondaryColor = .zero
        snapshot.tertiaryColor = .zero
        snapshot.textColor = .zero
        snapshot.highContrastColor = .zero
        snapshot.generation += 1
    }

    private static func isValidPalette(
        _ primary: SIMD3<Double>?, _ secondary: SIMD3<Double>?, _ tertiary: SIMD3<Double>?,
        _ text: SIMD3<Double>?, _ contrast: SIMD3<Double>?
    ) -> Bool {
        primary.map(isNormalizedColor) != false && secondary.map(isNormalizedColor) != false
            && tertiary.map(isNormalizedColor) != false && text.map(isNormalizedColor) != false
            && contrast.map(isNormalizedColor) != false
    }

    nonisolated private static func isNormalizedColor(
        _ value: SIMD3<Double>
    ) -> Bool {
        value.x.isFinite && value.y.isFinite && value.z.isFinite
            && (0...1).contains(value.x)
            && (0...1).contains(value.y)
            && (0...1).contains(value.z)
    }

    private static func isValidTimeline(_ value: Snapshot.Timeline) -> Bool {
        value.position.isFinite && value.position >= 0
            && value.duration.isFinite && value.duration >= 0
    }

    private static func isValidProperties(_ value: Snapshot.Properties) -> Bool {
        isValidMediaProperty(value.title) && isValidMediaProperty(value.artist)
            && isValidMediaProperty(value.subTitle) && isValidMediaProperty(value.albumTitle)
            && isValidMediaProperty(value.albumArtist) && isValidMediaProperty(value.genres)
            && isValidMediaProperty(value.contentType)
    }

    nonisolated private static func isValidMediaProperty(
        _ value: String
    ) -> Bool {
        guard value.utf8.count <= maximumMediaPropertyUTF8ByteCount else {
            return false
        }
        return !value.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0)
        })
    }
}
