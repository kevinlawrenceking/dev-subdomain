<!--- Ticket 2823: sort key for "sort relationships by last name".
      Derives a surname from col1 (contactFullName) in SQL; no schema or view change.
      Steps, in order:
        1. drop parenthetical notes such as the "(I)" / "(II)" name disambiguators
        2. turn punctuation into spaces, keeping apostrophes and hyphens inside a word
           (O'Brien, Smith-Jones); the curly apostrophe counts as an apostrophe
        3. collapse runs of whitespace and trim
        4. strip trailing suffixes: Jr, Sr, II, III, IV and the credentials CSA, Esq,
           PhD, MD, Inc, LLC (only after another word, so a one-word name keeps its word)
        5. take the last remaining word
      A one-word name sorts by that word. Names made only of a parenthetical note get an
      empty key; callers add col1 as the secondary key so the order stays deterministic.
      Compound surnames ("de la Cruz") sort by their last word; accepted for this ticket.
      The value is a fixed SQL fragment with no user input. --->
<cfset lastNameSortSql = "SUBSTRING_INDEX(REGEXP_REPLACE(TRIM(REGEXP_REPLACE(REGEXP_REPLACE(REGEXP_REPLACE(COALESCE(col1, ''), '\\([^)]*\\)', ' '), '[^[:alnum:][:space:]''\\x{2019}-]|(?<![[:alnum:]])[''\\x{2019}-]|[''\\x{2019}-](?![[:alnum:]])', ' '), '[[:space:]]+', ' ')), '( (jr|sr|ii|iii|iv|csa|esq|phd|md|inc|llc))+$', '', 1, 0, 'i'), ' ', -1)" />
