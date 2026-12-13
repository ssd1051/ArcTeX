extension LiveSlides {
    // Only the host handlers below touch Office. The controller runs unchanged against
    // a fake presentation collection in tests, without launching PowerPoint.
    static let controller = #"""
    use framework "Foundation"
    use scripting additions

    on run argv
        with timeout of 90 seconds
            set expectedPath to current application's NSString's stringWithString:(item 1 of argv)
            set chosen to missing value
            set deckCount to my hostCount()
            repeat with n from 1 to deckCount
                set candidate to my deckAt(n as integer)
                if (expectedPath's isEqualToString:(my identityOf(candidate))) as boolean then
                    if chosen is not missing value then return "ambiguous"
                    set chosen to candidate
                end if
            end repeat
            if chosen is missing value then return "closed"
            if item 2 of argv is "check-edits" then return my editState(chosen)
            set original to current application's NSArray's arrayWithArray:(my identifiersOf(chosen))
            set hasMatch to false
            repeat with wanted in items 3 thru -1 of argv
                if (original's containsObject:(wanted as integer)) as boolean then
                    set hasMatch to true
                    exit repeat
                end if
            end repeat
            if not hasMatch then return "missing"
            if not ((expectedPath's isEqualToString:(my identityOf(chosen))) as boolean) then return "stale"
            if item 2 of argv is "save-linked" then return my saveOriginal(chosen)
            my copyPDF(chosen, item 2 of argv)
            if not ((expectedPath's isEqualToString:(my identityOf(chosen))) as boolean) then return "stale"
            if not ((original's isEqualToArray:(my identifiersOf(chosen))) as boolean) then return "stale"
            set encoded to current application's NSJSONSerialization's dataWithJSONObject:original options:0 |error|:(missing value)
            return (current application's NSString's alloc()'s initWithData:encoded encoding:4) as text
        end timeout
    end run
    """#

    static let script = controller + "\n" + host

    static let host = #"""
    on hostCount()
        if application id "com.microsoft.Powerpoint" is not running then return 0
        tell application id "com.microsoft.Powerpoint" to return count of presentations
    end hostCount

    on deckAt(n)
        tell application id "com.microsoft.Powerpoint" to return presentation n
    end deckAt

    on identityOf(deckRef)
        tell application id "com.microsoft.Powerpoint"
            try
                return (full name of deckRef) as text
            on error messageText number errorCode
                if errorCode is -1743 or errorCode is -1744 or errorCode is -1712 then error messageText number errorCode
                return ""
            end try
        end tell
    end identityOf

    on identifiersOf(deckRef)
        tell application id "com.microsoft.Powerpoint"
            set totalSlides to count of slides of deckRef
            try
                set allIDs to slide ID of every slide of deckRef
                if class of allIDs is list and (count allIDs) is totalSlides then return allIDs
            on error messageText number errorCode
                if errorCode is -1743 or errorCode is -1744 or errorCode is -1712 then error messageText number errorCode
            end try
            -- Older PowerPoint versions may only expose an individual slide's ID.
            set allIDs to {}
            repeat with n from 1 to totalSlides
                set end of allIDs to (slide ID of slide n of deckRef) as integer
            end repeat
            return allIDs
        end tell
    end identifiersOf

    on editState(deckRef)
        tell application id "com.microsoft.Powerpoint"
            if (saved of deckRef) then return "clean"
            return "dirty"
        end tell
    end editState

    on saveOriginal(deckRef)
        tell application id "com.microsoft.Powerpoint"
            if (read only of deckRef) then return "read-only"
            if (saved of deckRef) then return "clean"
            save deckRef
            if (saved of deckRef) then return "saved"
            return "failure"
        end tell
    end saveOriginal

    on copyPDF(deckRef, targetPath)
        set outputFile to POSIX file targetPath
        tell application id "com.microsoft.Powerpoint"
            save deckRef in outputFile as save as PDF
        end tell
    end copyPDF
    """#
}
