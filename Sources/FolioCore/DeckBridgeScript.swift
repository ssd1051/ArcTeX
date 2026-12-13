extension DeckBridge {
    static let controller = #"""
    use framework "Foundation"
    use scripting additions

    on matchPath(expected, nativeName, op)
        set raw to current application's NSString's stringWithString:nativeName
        if (expected's isEqualToString:raw) as boolean then return true
        if op is not "load" then return false
        if nativeName starts with "file://" then
            set u to current application's NSURL's URLWithString:nativeName
            set raw to u's |path|()
        else if nativeName does not start with "/" and nativeName does not contain "://" and nativeName contains ":" then
            set raw to current application's NSString's stringWithString:(POSIX path of nativeName)
        end if
        if raw is missing value or not ((raw's hasPrefix:"/") as boolean) then return false
        set actual to raw's stringByResolvingSymlinksInPath()'s precomposedStringWithCanonicalMapping()
        return (actual's isEqualToString:(expected's precomposedStringWithCanonicalMapping())) as boolean
    end matchPath

    on run argv
        with timeout of 90 seconds
            set op to item 1 of argv
            set arg to item 2 of argv
            set expected to current application's NSString's stringWithString:(item 3 of argv)
            set chosen to missing value
            repeat with n from 1 to my hostCount()
                set candidate to my deckAt(n as integer)
                set nativeName to my identityOf(candidate)
                if my matchPath(expected, nativeName, op) then
                    if chosen is not missing value then return "ambiguous"
                    set chosen to candidate
                    set origin to nativeName
                end if
            end repeat
            if chosen is missing value then return "closed"
            set original to current application's NSArray's arrayWithArray:(my identifiersOf(chosen))
            set pathKey to current application's NSString's stringWithString:origin
            if not ((pathKey's isEqualToString:(my identityOf(chosen))) as boolean) then return "stale"
            if op is "focus" then
                set wanted to arg as integer
                if not ((original's containsObject:wanted) as boolean) then return "missing"
                set offsetIndex to (original's indexOfObject:wanted) as integer
                return my focusSlide(origin, offsetIndex + 1, wanted)
            end if
            if op is not "load" then error "Invalid operation" number -1701
            set deckTitle to my titleOf(chosen)
            my copyPDF(chosen, arg)
            if not ((pathKey's isEqualToString:(my identityOf(chosen))) as boolean) then return "stale"
            if not ((original's isEqualToArray:(my identifiersOf(chosen))) as boolean) then return "stale"
            set resultMap to current application's NSDictionary's dictionaryWithObjects:{origin, deckTitle, original} forKeys:{"path", "title", "ids"}
            set encoded to current application's NSJSONSerialization's dataWithJSONObject:resultMap options:0 |error|:(missing value)
            return (current application's NSString's alloc()'s initWithData:encoded encoding:4) as text
        end timeout
    end run
    """#

    static let script = controller + "\n" + LiveSlides.host + "\n" + #"""
    on titleOf(d)
        tell application id "com.microsoft.Powerpoint" to return name of d as text
    end titleOf

    on focusSlide(nativeName, pageNumber, wanted)
        set keyPath to current application's NSString's stringWithString:nativeName
        tell application id "com.microsoft.Powerpoint"
            repeat with n from 1 to count of document windows
                set w to document window (n as integer)
                set deckRef to presentation of w
                if (keyPath's isEqualToString:(my identityOf(deckRef))) as boolean then
                    if (slide ID of slide pageNumber of deckRef) is not wanted then return "stale"
                    if (view type of w) is not normal view then set view type of w to normal view
                    go to slide view of w number pageNumber
                    if (slide ID of slide of view of w) is not wanted then return "stale"
                    if not (active of w) then activate w
                    activate
                    repeat 15 times
                        delay 0.1
                        set frontWin to active window
                        set frontDeck to presentation of frontWin
                        if (keyPath's isEqualToString:(my identityOf(frontDeck))) as boolean then
                            if (slide ID of slide of view of frontWin) is wanted then return "ok"
                        end if
                    end repeat
                    return "unfocused"
                end if
            end repeat
        end tell
        return "unfocused"
    end focusSlide
    """#
}
