------------------------------ MODULE IdleMacs -------------------------------
\* Model (c): one sticky note in an iCloud vault that two Macs have open. Mac A is
\* typed on. Mac B shows the same note and the person never touches it there.
\* Both Macs run the same conflict sweep and duplicate heal; each has its own write
\* lineage (WriteLineage is machine-local: B has never written the note, so its
\* lineage is empty and it cannot tell A's older saves from another writer's text).
\*
\* Owner's rule: a Mac where the person has not edited a note never writes its file
\* (NoWriteWithoutLocalEdit). Writing includes the merge and the removal of the
\* conflict versions, which iCloud also uploads. ALLOW_OLD_IDLE_WRITES = TRUE brings
\* back the code before that rule: an idle Mac resolves like a Mac that was typed on, and
\* its window writes the text it took in when it loses the key (BlurB).
\*
\* This module is separate from NoteDocument.tla on purpose: a second app instance in
\* that model would multiply every config's state space. It reuses the text operators
\* of LineMerge.tla. The merge rule of the Mac that was typed on is a reduction of the
\* sweep of NoteDocument.tla (an own older version is dropped, the file or the version
\* wins by date), which that model checks in full.
\*
\* Text: "a", "b" lines A typed; "r" replaces the first line; "y" a line B typed
\* (ALLOW_B_TYPES); "D" a "Conflicted copy" divider.

EXTENDS LineMerge, FiniteSets, Naturals, Sequences

CONSTANTS
  ALLOW_OLD_IDLE_WRITES,
  ALLOW_OLD_VERSION_AUTHORITY,  \* TRUE: a version that holds this Mac's last text counts as its own, whoever saved it
  ALLOW_OLD_TEXT_AUTHORITY,     \* TRUE: a file that holds this Mac's last text counts as its own, whoever wrote it
  ALLOW_B_TYPES,           \* the person later types one line on B
  ALLOW_SELF_CONFLICT,     \* iCloud keeps an older save of A as a conflict version (hypothesis H1)
  ALLOW_DUPLICATE,         \* iCloud makes a numbered duplicate holding an older save of A
  MAX_FAULTS,              \* how often iCloud keeps an older save or a numbered duplicate
  MAX_CONFLICTS,           \* how many uploads from a stale revision iCloud turns into a conflict version
  MAX_RELAUNCHES           \* how often the app restarts on a Mac

Macs == {"A", "B"}
NoVer == [has |-> FALSE, txt |-> <<>>, kind |-> "none", by |-> "none"]
Other(m) == IF m = "A" THEN "B" ELSE "A"

VARIABLES
  file,      \* [Macs -> body]  the note file as that Mac has it
  fileBy,    \* [Macs -> Macs or none]  the Mac whose write the file's bytes are (a save of the same text is another write)
  cloudBy,   \* the Mac whose write the cloud's bytes are
  rev,       \* [Macs -> Nat]   cloud revision the file derives from
  dirty,     \* [Macs -> BOOLEAN]  written locally, not uploaded yet
  cloud, crev,
  cv,        \* the one other version iCloud keeps (conflict version or numbered duplicate)
  seen,      \* [Macs -> BOOLEAN]  the Mac has heard of cv
  lin, linNew,  \* WriteLineage per Mac: bodies it wrote, and the newest
  edited,    \* [Macs -> BOOLEAN]  the person has edited the note on that Mac (it stays true: not a session flag)
  pend,      \* [Macs -> BOOLEAN]  the Mac's window took in an outside change while the caret was in the note
  resolved,  \* [Macs -> BOOLEAN]  the Mac's write also marks the seen version resolved and removes it
  idleWrite, \* some Mac wrote the file with no local edit
  typed, used, faults, nconf, nrel

vars == <<fileBy, cloudBy, nrel, pend, file, rev, dirty, cloud, crev, cv, seen, lin, linNew, edited, resolved, idleWrite, typed, used, faults, nconf>>

Init ==
  /\ pend = [m \in Macs |-> FALSE]
  /\ fileBy = [m \in Macs |-> IF m = "A" THEN "A" ELSE "none"] /\ cloudBy = "none"
  /\ file = [m \in Macs |-> <<>>] /\ rev = [m \in Macs |-> 0] /\ dirty = [m \in Macs |-> FALSE]
  /\ cloud = <<>> /\ crev = 0 /\ cv = NoVer /\ seen = [m \in Macs |-> FALSE]
  /\ lin = [m \in Macs |-> IF m = "A" THEN {<<>>} ELSE {}]
  /\ linNew = [m \in Macs |-> <<>>]
  /\ edited = [m \in Macs |-> m = "A"] /\ resolved = [m \in Macs |-> FALSE]
  /\ idleWrite = FALSE /\ typed = {} /\ used = {} /\ faults = 0 /\ nconf = 0 /\ nrel = 0

\* The Mac wrote the file's current content, or the version is its own earlier save. Both come
\* from its persisted lineage.
TrueAuthority(m) == lin[m] # {} /\ (fileBy[m] = m \/ (cv.by = m /\ cv.txt \in lin[m]))

\* A write by Mac m: the file changes, the lineage records it, the upload is pending.
\* `person` says the write is the person's own typing; any other write needs an edit or authority.
WriteBody(m, b, person) ==
  /\ file' = [file EXCEPT ![m] = b] /\ fileBy' = [fileBy EXCEPT ![m] = m] /\ dirty' = [dirty EXCEPT ![m] = TRUE]
  /\ lin' = [lin EXCEPT ![m] = @ \cup {b}] /\ linNew' = [linNew EXCEPT ![m] = b]
  /\ idleWrite' = (idleWrite \/ (~person /\ ~(edited[m] \/ TrueAuthority(m))))

\* NoteStore.resolveConflict / DailyNote.healDuplicates, for the version cv: result of the
\* merge on Mac m. `cvWins`: the version is the newer by date.
Merged(m, cvWins) ==
  LET f == file[m]  c == cv.txt  nw == linNew[m]
      dropOwn == lin[m] # {} /\ cv.by = m /\ c \in lin[m] /\ c # nw /\ Covered(nw, f)
      w == IF cvWins THEN c ELSE f
      l == IF cvWins THEN f ELSE c
  IN IF dropOwn \/ c = f THEN f ELSE MergeVersions(w, l, FALSE, TRUE).c

\* Versions a Mac may process: it is up to date with the cloud and has nothing to upload.
Settled(m) == ~dirty[m] /\ rev[m] = crev

\* The sweep (kind conflict) and the heal (kind duplicate) run at launch, on file events and
\* on timers: any time the Mac has heard of the version. A Mac merges on disk only with
\* authority, which comes from its persisted write lineage: it wrote the file's current
\* content, or the version is its own earlier save. A Mac with an empty lineage (B, where
\* nobody typed) never has it, and a Mac that another Mac wrote after loses it. It is no
\* session flag, so a relaunch (Relaunch) changes nothing about it.
Authority(m) ==
  IF ALLOW_OLD_VERSION_AUTHORITY
    THEN lin[m] # {} /\ (file[m] = linNew[m] \/ cv.txt \in lin[m] \/ cv.txt = linNew[m])
    ELSE IF ALLOW_OLD_TEXT_AUTHORITY
      THEN lin[m] # {} /\ (file[m] = linNew[m] \/ (cv.by = m /\ cv.txt \in lin[m]))
      ELSE TrueAuthority(m)
MayResolve(m) == Authority(m) \/ ALLOW_OLD_IDLE_WRITES

Resolve(m, kindIsDup) ==
  /\ cv.has /\ seen[m] /\ (cv.kind = "dup") = kindIsDup /\ Settled(m) /\ MayResolve(m)
  /\ \E cvWins \in BOOLEAN :
       LET r == Merged(m, cvWins) IN
       IF r = file[m]
         THEN \* nothing to write; removing the version is still a change iCloud uploads
              /\ cv' = NoVer /\ seen' = [x \in Macs |-> FALSE]
              /\ idleWrite' = (idleWrite \/ ~(edited[m] \/ TrueAuthority(m)))
              /\ UNCHANGED <<fileBy, cloudBy, pend, nrel, file, rev, dirty, cloud, crev, lin, linNew, edited, resolved, typed, used, faults, nconf>>
         ELSE /\ WriteBody(m, r, FALSE)
              /\ resolved' = [resolved EXCEPT ![m] = TRUE]
              /\ UNCHANGED <<cloudBy, pend, nrel, rev, cloud, crev, cv, seen, edited, typed, used, faults, nconf>>

Sweep(m) == Resolve(m, FALSE)
Heal(m)  == Resolve(m, TRUE)

\* The person types on Mac m. A types a, then b, or replaces the first line by r. B (if the
\* person ever uses it) appends y to the merged text it shows; the save writes that merge,
\* marks the versions resolved and removes them.
TypeA ==
  /\ \/ /\ "a" \notin used
        /\ file["A"] = <<>>
        /\ WriteBody("A", <<"a">>, TRUE) /\ typed' = typed \cup {"a"} /\ used' = used \cup {"a"}
     \/ /\ "b" \notin used /\ "a" \in used
        /\ WriteBody("A", Append(file["A"], "b"), TRUE) /\ typed' = typed \cup {"b"} /\ used' = used \cup {"b"}
     \/ /\ "r" \notin used /\ file["A"] # <<>> /\ file["A"][1] = "a"
        /\ WriteBody("A", <<"r">> \o TailOf(file["A"], <<"a">>), TRUE)
        /\ typed' = (typed \ {"a"}) \cup {"r"} /\ used' = used \cup {"r"}
  /\ edited' = [edited EXCEPT !["A"] = TRUE]
  /\ UNCHANGED <<cloudBy, pend, nrel, rev, cloud, crev, cv, seen, resolved, faults, nconf>>

\* The person edits the note on B: a plain save of the text on disk. B's sweep then resolves
\* a version like any Mac with authority (Sweep).
TypeB ==
  /\ ALLOW_B_TYPES /\ "y" \notin used
  /\ edited' = [edited EXCEPT !["B"] = TRUE]
  /\ WriteBody("B", Append(file["B"], "y"), TRUE)
  /\ typed' = typed \cup {"y"} /\ used' = used \cup {"y"}
  /\ UNCHANGED <<cloudBy, pend, nrel, rev, cloud, crev, cv, seen, resolved, faults, nconf>>

\* The person changes something that is not the text on B (the colour): a save of the same text.
SaveB ==
  /\ ALLOW_B_TYPES /\ ~edited["B"]
  /\ edited' = [edited EXCEPT !["B"] = TRUE]
  /\ WriteBody("B", file["B"], TRUE)
  /\ UNCHANGED <<cloudBy, pend, nrel, rev, cloud, crev, cv, seen, resolved, typed, used, faults, nconf>>

\* B's window has the caret in the note when the outside change arrives and takes it in when
\* it loses the key (NoteDocument.blur). Before the rule that persisted the buffer; now
\* only a buffer that differs from what is on disk is persisted, and this one does not.
BlurB ==
  /\ pend["B"]
  /\ pend' = [pend EXCEPT !["B"] = FALSE]
  /\ IF ALLOW_OLD_IDLE_WRITES
       THEN /\ WriteBody("B", file["B"], FALSE)
            /\ UNCHANGED <<cloudBy, nrel, rev, cloud, crev, cv, seen, edited, resolved, typed, used, faults, nconf>>
       ELSE UNCHANGED <<fileBy, cloudBy, nrel, file, rev, dirty, cloud, crev, cv, seen, lin, linNew, edited, resolved, idleWrite, typed, used, faults, nconf>>

\* The app restarts on Mac m: what it had noticed (a version, an outside change in a window)
\* is gone, the lineage and the files stay.
Relaunch(m) ==
  /\ nrel < MAX_RELAUNCHES /\ nrel' = nrel + 1
  /\ seen' = [seen EXCEPT ![m] = FALSE] /\ pend' = [pend EXCEPT ![m] = FALSE]
  /\ UNCHANGED <<fileBy, cloudBy, file, rev, dirty, cloud, crev, cv, lin, linNew, edited, resolved, idleWrite, typed, used, faults, nconf>>

\* iCloud ------------------------------------------------------------------------------
Upload(m) ==
  /\ dirty[m]
  /\ IF rev[m] = crev
       THEN /\ cloud' = file[m] /\ cloudBy' = fileBy[m] /\ crev' = crev + 1
            /\ rev' = [rev EXCEPT ![m] = crev + 1] /\ dirty' = [dirty EXCEPT ![m] = FALSE]
            /\ IF resolved[m] THEN /\ cv' = NoVer /\ seen' = [x \in Macs |-> FALSE]
                              ELSE UNCHANGED <<pend, nrel, cv, seen>>
            /\ resolved' = [resolved EXCEPT ![m] = FALSE]
            /\ UNCHANGED <<fileBy, pend, nrel, file, lin, linNew, edited, idleWrite, typed, used, faults, nconf>>
       ELSE \* both Macs wrote from different revisions: iCloud keeps one as the file, the other
            \* as a conflict version (one version at a time: the upload waits while one exists)
            /\ ~cv.has /\ nconf < MAX_CONFLICTS /\ nconf' = nconf + 1
            /\ \E localWins \in BOOLEAN :
                 /\ cloud' = IF localWins THEN file[m] ELSE cloud
                 /\ cloudBy' = IF localWins THEN fileBy[m] ELSE cloudBy
                 /\ cv' = [has |-> TRUE, kind |-> "conflict", txt |-> IF localWins THEN cloud ELSE file[m],
                           by |-> IF localWins THEN Other(m) ELSE m]
                 /\ rev' = [rev EXCEPT ![m] = IF localWins THEN crev + 1 ELSE rev[m]]
            /\ crev' = crev + 1 /\ dirty' = [dirty EXCEPT ![m] = FALSE]
            /\ seen' = [x \in Macs |-> FALSE] /\ resolved' = [resolved EXCEPT ![m] = FALSE]
            /\ UNCHANGED <<fileBy, pend, nrel, file, lin, linNew, edited, idleWrite, typed, used, faults>>

\* WriteLineage.adopted: taking over text that lacks lines of the old text ends the lineage
\* (an earlier own save may then hold the only copy of those lines).
Download(m) ==
  /\ ~dirty[m] /\ rev[m] < crev
  /\ file' = [file EXCEPT ![m] = cloud] /\ fileBy' = [fileBy EXCEPT ![m] = cloudBy] /\ rev' = [rev EXCEPT ![m] = crev]
  /\ lin' = IF Covered(file[m], cloud) THEN lin ELSE [lin EXCEPT ![m] = {}]
  /\ pend' = [pend EXCEPT ![m] = TRUE]
  /\ edited' = [edited EXCEPT ![m] = FALSE]
  /\ UNCHANGED <<cloudBy, nrel, dirty, cloud, crev, cv, seen, linNew, resolved, idleWrite, typed, used, faults, nconf>>

SeeVersion(m) ==
  /\ cv.has /\ ~seen[m] /\ seen' = [seen EXCEPT ![m] = TRUE]
  /\ UNCHANGED <<fileBy, cloudBy, pend, nrel, file, rev, dirty, cloud, crev, cv, lin, linNew, edited, resolved, idleWrite, typed, used, faults, nconf>>

\* H1: iCloud keeps an older save of either Mac (the other kind: a numbered duplicate).
OlderOwnSave(kind) ==
  /\ faults < MAX_FAULTS /\ ~cv.has
  /\ \E m \in Macs : \E e \in lin[m] :
       /\ e # <<>> /\ e # cloud /\ e # linNew[m]
       /\ cv' = [has |-> TRUE, kind |-> kind, txt |-> e, by |-> m]
  /\ faults' = faults + 1 /\ seen' = [x \in Macs |-> FALSE]
  /\ UNCHANGED <<fileBy, cloudBy, pend, nrel, file, rev, dirty, cloud, crev, lin, linNew, edited, resolved, idleWrite, typed, used, nconf>>

SelfConflict == ALLOW_SELF_CONFLICT /\ OlderOwnSave("conflict")
Duplicate    == ALLOW_DUPLICATE /\ OlderOwnSave("dup")

Next ==
  \/ TypeA \/ TypeB \/ SaveB \/ BlurB \/ SelfConflict \/ Duplicate
  \/ \E m \in Macs : Relaunch(m) \/ Upload(m) \/ Download(m) \/ SeeVersion(m) \/ Sweep(m) \/ Heal(m)

Spec == Init /\ [][Next]_vars
Fairness == \A m \in Macs : WF_vars(Upload(m)) /\ WF_vars(Download(m)) /\ WF_vars(SeeVersion(m))
                            /\ WF_vars(Sweep(m)) /\ WF_vars(Heal(m))
LiveSpec == Spec /\ Fairness

-----------------------------------------------------------------------------
\* Rules

TypeOK ==
  /\ fileBy \in [Macs -> Macs \cup {"none"}] /\ cloudBy \in Macs \cup {"none"}
  /\ cv.kind \in {"none", "conflict", "dup"} /\ cv.by \in Macs \cup {"none"} /\ idleWrite \in BOOLEAN
  /\ \A m \in Macs : Toks(file[m]) \subseteq {"a", "b", "r", "y", "D"}

\* The owner's rule: a Mac where nobody edited the note never writes its file.
NoWriteWithoutLocalEdit == ~idleWrite

\* The owner's scenario: A types, B is idle, iCloud syncs with delays. No file ever holds a
\* "Conflicted copy" block: no writer except A and the iCloud versions of A's own saves exist.
NoConflictBlock ==
  /\ "D" \notin Toks(cloud)
  /\ \A m \in Macs : "D" \notin Toks(file[m])

\* Every line typed is in a file, the cloud, or the version iCloud keeps.
TypedTextKept ==
  typed \subseteq (Toks(cloud) \cup Toks(file["A"]) \cup Toks(file["B"]) \cup Toks(cv.txt))

\* A version iCloud keeps is eventually resolved: A was typed on, so A resolves it.
VersionsResolved == [](cv.has => <>(~cv.has))

=============================================================================
