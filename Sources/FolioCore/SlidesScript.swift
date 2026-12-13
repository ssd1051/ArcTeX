extension Slides {
    static let script = #"""
    use framework "Foundation"
    use scripting additions

    on readWindow(viewKind, ordinal)
        tell application id "com.microsoft.Powerpoint"
            if viewKind is "show" then
                set winRef to slide show window ordinal
                set currentSlide to slide of slideshow view of winRef
            else
                set winRef to document window ordinal
                set currentSlide to slide of view of winRef
            end if
            set deckRef to presentation of winRef
            set deckTitle to (name of deckRef) as text
            set deckPath to ""
            try
                set deckPath to (full name of deckRef) as text
            end try
            set nativeID to ""
            try
                set nativeID to (id of winRef) as text
            end try
            set pageIndex to (slide index of currentSlide) as text
            set pageCount to (count of slides of deckRef) as text
            set pageID to (slide ID of currentSlide) as text
            set rowData to {viewKind, ordinal as text, deckTitle, deckPath, pageIndex, pageCount, pageID, nativeID}
            return {rowData, deckRef}
        end tell
    end readWindow

    on jsonRows(windowRows)
        set jsonData to current application's NSJSONSerialization's dataWithJSONObject:windowRows options:0 |error|:(missing value)
        return (current application's NSString's alloc()'s initWithData:jsonData encoding:4) as text
    end jsonRows

    on allWindows()
        tell application id "com.microsoft.Powerpoint"
            set showCount to count of slide show windows
            set editCount to count of document windows
        end tell
        set windowRows to {}
        repeat with windowType in {{"show", showCount}, {"edit", editCount}}
            repeat with n from 1 to item 2 of windowType
                try
                    set pairData to my readWindow(item 1 of windowType, n as integer)
                    set end of windowRows to item 1 of pairData
                on error messageText number errorCode
                    -- Normal and slide show windows have slides. Master and outline views may not.
                    if errorCode is -1743 or errorCode is -1744 or errorCode is -1712 then error messageText number errorCode
                end try
            end repeat
        end repeat
        if (count windowRows) is 0 and showCount + editCount > 0 then error "No slide" number -2701
        return my jsonRows(windowRows)
    end allWindows

    on exportPage(expectedRow, pdfPath)
        set viewKind to item 1 of expectedRow
        set ordinal to (item 2 of expectedRow) as integer
        set pairData to my readWindow(viewKind, ordinal)
        set expected to current application's NSArray's arrayWithArray:expectedRow
        if not ((expected's isEqualToArray:(item 1 of pairData)) as boolean) then return "stale"
        set deckRef to item 2 of pairData
        set outputFile to POSIX file pdfPath
        tell application id "com.microsoft.Powerpoint"
            save deckRef in outputFile as save as PDF
        end tell
        set finalData to my readWindow(viewKind, ordinal)
        if not ((expected's isEqualToArray:(item 1 of finalData)) as boolean) then return "stale"
        return "ok"
    end exportPage

    on run argv
        if application id "com.microsoft.Powerpoint" is not running then return "[]"
        with timeout of 90 seconds
            if item 1 of argv is "list" then return my allWindows()
            if item 1 of argv is "export" and (count argv) is 10 then
                return my exportPage(items 2 thru 9 of argv, item 10 of argv)
            end if
            error "Invalid operation" number -1701
        end timeout
    end run
    """#
}
