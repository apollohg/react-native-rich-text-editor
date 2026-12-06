const TRANSCRIPT_REQUEST_ID: u64 = 70_090_000;
const TRANSCRIPT_PARAGRAPHS: usize = SHARED_SNAPSHOT_PARAGRAPHS;
const TRANSCRIPT_BURST_MILLIS: u64 = 10;
const TRANSCRIPT_BOUNDARY_MILLIS: u64 = 5_000;
const TRANSCRIPT_BURST: usize = 5;
const TRANSCRIPT_DELETES: usize = 3;
const TRANSCRIPT_REDOS: usize = 3;
const SNAPSHOT_EXCLUDING_METADATA_LIMIT: usize = 64 * 1024;
const TRANSCRIPT_PASTE: &str = "pasted words";

struct HistoryTranscript {
    engine: YrsDocumentEngine,
    peer: YrsDocumentEngine,
    clock: Arc<std::sync::atomic::AtomicU64>,
    request: u64,
    lines: Vec<String>,
}

fn sha256_hex(bytes: &[u8]) -> String {
    use sha2::Digest;
    sha2::Sha256::digest(bytes)
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

impl HistoryTranscript {
    fn new(editing_limits: crate::yrs_engine::EditingLimits) -> Self {
        let clock = Arc::new(std::sync::atomic::AtomicU64::new(1));
        let history_clock = Arc::clone(&clock);
        let engine = YrsDocumentEngine::new_with_history_clock(
            transaction_engine_config(editing_limits),
            Arc::new(move || history_clock.load(std::sync::atomic::Ordering::SeqCst)),
        )
        .unwrap();
        let peer = YrsDocumentEngine::new(YrsEngineConfig {
            initialization_mode: crate::yrs_engine::InitializationMode::AwaitRemote,
            ..transaction_engine_config(crate::yrs_engine::EditingLimits::default())
        })
        .unwrap();
        Self {
            engine,
            peer,
            clock,
            request: TRANSCRIPT_REQUEST_ID,
            lines: Vec::new(),
        }
    }

    fn next_request(&mut self) -> u64 {
        self.request += 1;
        self.request
    }

    fn advance(&self, millis: u64) {
        self.clock
            .fetch_add(millis, std::sync::atomic::Ordering::SeqCst);
    }

    fn record(&mut self, label: &str) {
        let state = self.engine.encoded_state().unwrap();
        let delta = match self.peer.encoded_state() {
            Ok(peer_state) if !peer_state.is_empty() => yrs::diff_updates_v1(
                &state,
                &yrs::encode_state_vector_from_update_v1(&peer_state).unwrap(),
            )
            .unwrap(),
            _ => state.clone(),
        };
        let request = self.next_request();
        self.peer.apply_remote_update_v1(request, &delta).unwrap();
        assert_eq!(self.peer.document_json(), self.engine.document_json(), "{label}");
        self.lines.push(format!(
            "{label} state={} peer={} json={} selection={:?} undo={} redo={}",
            sha256_hex(&state),
            sha256_hex(&self.peer.encoded_state().unwrap()),
            sha256_hex(self.engine.document_json().unwrap().to_string().as_bytes()),
            self.engine.resolved_selection(),
            self.engine.can_undo(),
            self.engine.can_redo(),
        ));
    }

    fn select(&mut self, anchor: u32, head: u32) {
        let request = self.next_request();
        select_text(&mut self.engine, request, anchor, head);
    }

    fn command(&mut self, label: &str, command: TypedCommand) {
        let request = self.next_request();
        self.engine
            .apply_command(request, command)
            .unwrap_or_else(|error| panic!("{label}: {error:?}"));
        self.record(label);
    }

    fn input(&mut self, label: &str, command: TypedCommand, caret: u32) {
        let request = self.next_request();
        let point = RevisionedPosition {
            offset: caret,
            kind: EditorOffsetKind::Scalar,
            affinity: Affinity::After,
        };
        self.engine
            .apply_command_at_selection_with_outbox(
                request,
                command,
                SelectionInput::Text {
                    anchor: point,
                    head: point,
                },
                TransactionOrigin::LocalInput,
                None,
            )
            .unwrap_or_else(|error| panic!("{label}: {error:?}"));
        self.record(label);
    }

    fn coalescing_insert(&mut self, label: &str, caret: u32) {
        let request = self.next_request();
        let revision = self.engine.revision();
        self.engine
            .apply_typed_transaction(TypedTransaction {
                request_id: request,
                base_document_revision: revision,
                origin: TransactionOrigin::LocalInput,
                operations: vec![TypedOperation::InsertText {
                    at: RevisionedPosition {
                        offset: caret,
                        kind: EditorOffsetKind::Scalar,
                        affinity: Affinity::After,
                    },
                    text: "x".into(),
                    marks: Vec::new(),
                }],
                selection_intent: SelectionIntent::UseOperationResult,
                history_policy: HistoryPolicy::Auto,
            })
            .unwrap_or_else(|error| panic!("{label}: {error:?}"));
        self.record(label);
    }

    fn undo(&mut self, label: &str) -> bool {
        let request = self.next_request();
        let undone = self.engine.undo(request).unwrap().is_some();
        self.record(label);
        undone
    }

    fn redo(&mut self, label: &str) -> bool {
        let request = self.next_request();
        let redone = self.engine.redo(request).unwrap().is_some();
        self.record(label);
        redone
    }
}

fn history_transcript(
    editing_limits: crate::yrs_engine::EditingLimits,
    retains_document_snapshots: bool,
) -> Vec<String> {
    let _clients = crate::test_support::deterministic_clients::DeterministicClients::new();
    let mut transcript = HistoryTranscript::new(editing_limits);
    transcript
        .engine
        .import_json(BLOCK_LOCAL_RICH_DOCUMENT, TransactionOrigin::DocumentImport)
        .unwrap();
    transcript.record("import");
    let request = transcript.next_request();
    transcript
        .engine
        .prepare_root_replacement_json(
            request,
            &loaded_article(TRANSCRIPT_PARAGRAPHS).to_string(),
            crate::yrs_engine::ReplacementHistory::UndoableBoundary,
        )
        .unwrap();
    transcript.record("load");
    let block = transcript
        .engine
        .derived_state
        .as_ref()
        .unwrap()
        .position_map
        .block(TRANSCRIPT_PARAGRAPHS / 2)
        .unwrap()
        .into_owned();
    let start = block.scalar_start + block.scalar_prefix_len;
    transcript.advance(TRANSCRIPT_BOUNDARY_MILLIS);
    let mut caret = start;
    for keystroke in 0..TRANSCRIPT_BURST {
        transcript.advance(TRANSCRIPT_BURST_MILLIS);
        transcript.coalescing_insert(&format!("burst {keystroke}"), caret);
        caret += 1;
    }
    transcript.advance(TRANSCRIPT_BOUNDARY_MILLIS);
    transcript.input(
        "bounded insert",
        TypedCommand::InsertText { text: "y".into() },
        caret,
    );
    caret += 1;
    transcript.advance(TRANSCRIPT_BOUNDARY_MILLIS);
    for delete in 0..TRANSCRIPT_DELETES {
        transcript.advance(TRANSCRIPT_BURST_MILLIS);
        transcript.input(
            &format!("delete {delete}"),
            TypedCommand::DeleteBackward,
            caret,
        );
        caret -= 1;
    }
    transcript.advance(TRANSCRIPT_BOUNDARY_MILLIS);
    transcript.select(start, start + 9);
    transcript.command(
        "bold",
        TypedCommand::ToggleMark {
            mark_type: "bold".into(),
        },
    );
    transcript.advance(TRANSCRIPT_BOUNDARY_MILLIS);
    transcript.select(start + 4, start + 4);
    transcript.command("split", TypedCommand::SplitBlock);
    transcript.advance(TRANSCRIPT_BOUNDARY_MILLIS);
    transcript.command(
        "paste",
        clipboard_paste(None, None, Some(TRANSCRIPT_PASTE.into()), true),
    );
    assert_eq!(
        transcript
            .engine
            .history
            .document_snapshot_identities_for_test()
            .iter()
            .flatten()
            .any(Option::is_some),
        retains_document_snapshots,
        "undo must exercise the intended restore path"
    );
    let mut undos = 0;
    while transcript.undo(&format!("undo {undos}")) {
        undos += 1;
    }
    for redo in 0..TRANSCRIPT_REDOS {
        assert!(transcript.redo(&format!("redo {redo}")));
    }
    transcript.advance(TRANSCRIPT_BOUNDARY_MILLIS);
    transcript.command(
        "edit after redo",
        TypedCommand::InsertText { text: "z".into() },
    );
    assert!(transcript.undo("undo after edit"));
    assert!(transcript.undo("second undo after edit"));
    assert!(transcript.redo("redo after edit"));
    transcript.lines
}

const DEFAULT_LIMIT_TRANSCRIPT: &[&str] = &[
    "import state=93f359d4e1f071f003972e9228b5a01330e5234bc05f4266b7356b40b3e3b604 peer=93f359d4e1f071f003972e9228b5a01330e5234bc05f4266b7356b40b3e3b604 json=ac3a5945522a3603da9e265f0dd20b249ac3e48150f547b86d8dfe9f84dcdc71 selection=Some(Text { anchor: ResolvedPoint { document: 1, scalar: 0, utf16: 0 }, head: ResolvedPoint { document: 1, scalar: 0, utf16: 0 } }) undo=false redo=false",
    "load state=895db2cd23d75f2823b373908d0e3f51f4199a084cbc575da3ac24187f0868b6 peer=895db2cd23d75f2823b373908d0e3f51f4199a084cbc575da3ac24187f0868b6 json=3e0843ceb012b4b6077a9e3ac6b716a565fd45f9dd576637beff4b1f74236ad4 selection=Some(Text { anchor: ResolvedPoint { document: 1, scalar: 0, utf16: 0 }, head: ResolvedPoint { document: 1, scalar: 0, utf16: 0 } }) undo=true redo=false",
    "burst 0 state=8bc772071536ef70a3aaab418bc7b4ccab6d6b77e84d211d25c0e7071350d4de peer=8bc772071536ef70a3aaab418bc7b4ccab6d6b77e84d211d25c0e7071350d4de json=4724c4d0f370eb27e50d1384b04ada148bea4b841d07ca664f3d770fad42770a selection=Some(Text { anchor: ResolvedPoint { document: 2198, scalar: 2185, utf16: 2197 }, head: ResolvedPoint { document: 2198, scalar: 2185, utf16: 2197 } }) undo=true redo=false",
    "burst 1 state=8c8c47a97cf86a2724796339f03bf683df0e3317d763a1a4581f5ea765c84e32 peer=8c8c47a97cf86a2724796339f03bf683df0e3317d763a1a4581f5ea765c84e32 json=fe4470945809bda6e1e337c8775018f509611b87bb0352c6aabed329c6485951 selection=Some(Text { anchor: ResolvedPoint { document: 2199, scalar: 2186, utf16: 2198 }, head: ResolvedPoint { document: 2199, scalar: 2186, utf16: 2198 } }) undo=true redo=false",
    "burst 2 state=de9d63a41b835733e97a69b2c987e2ed530c169be71367134ffaaa81834de9ea peer=de9d63a41b835733e97a69b2c987e2ed530c169be71367134ffaaa81834de9ea json=dbb76de6c14119ffef3cfaaf4dc51334b7534104e7b966d775224071cce7a050 selection=Some(Text { anchor: ResolvedPoint { document: 2200, scalar: 2187, utf16: 2199 }, head: ResolvedPoint { document: 2200, scalar: 2187, utf16: 2199 } }) undo=true redo=false",
    "burst 3 state=c9bd41a3e10f86b92a3e0f1289aadc2c7e0eda42734b41d531a6405cde18d7fd peer=c9bd41a3e10f86b92a3e0f1289aadc2c7e0eda42734b41d531a6405cde18d7fd json=4e3e0760c7956bdc50352ba44104df91d596dcea5c93297fcde2f8d0819b8f12 selection=Some(Text { anchor: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 }, head: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 } }) undo=true redo=false",
    "burst 4 state=4729a610533727355823a564e1c333ceaa8fec883aa55223c297dd11a0f90d3d peer=4729a610533727355823a564e1c333ceaa8fec883aa55223c297dd11a0f90d3d json=e2bd7d95272c5ed7dcb86e613902b2e8d57cdad819051dbf24303e96e24409f9 selection=Some(Text { anchor: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 } }) undo=true redo=false",
    "bounded insert state=05ebe697e951df2a7d3f86148b74c0c723585c1cbb8471518826ad0ee4c9af9f peer=05ebe697e951df2a7d3f86148b74c0c723585c1cbb8471518826ad0ee4c9af9f json=734ddb589b4e124e702dd0b08ad291577f6904d74ef3568aaa419064c03b652f selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 }, head: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 } }) undo=true redo=false",
    "delete 0 state=1dc9fa34c95b663cca882b0f09b01ba38353d14de2e3de78c174cab15a8b364b peer=1dc9fa34c95b663cca882b0f09b01ba38353d14de2e3de78c174cab15a8b364b json=e2bd7d95272c5ed7dcb86e613902b2e8d57cdad819051dbf24303e96e24409f9 selection=Some(Text { anchor: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 } }) undo=true redo=false",
    "delete 1 state=fa86864830ed0a36b939405570760dab1fa5a6a4dd65dd0859ad85e9dd12ba9a peer=fa86864830ed0a36b939405570760dab1fa5a6a4dd65dd0859ad85e9dd12ba9a json=4e3e0760c7956bdc50352ba44104df91d596dcea5c93297fcde2f8d0819b8f12 selection=Some(Text { anchor: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 }, head: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 } }) undo=true redo=false",
    "delete 2 state=15a0e520a07e6fcf5041eaa4538955c58877f4a9e6052e866b21c90b0a4f6eb4 peer=15a0e520a07e6fcf5041eaa4538955c58877f4a9e6052e866b21c90b0a4f6eb4 json=dbb76de6c14119ffef3cfaaf4dc51334b7534104e7b966d775224071cce7a050 selection=Some(Text { anchor: ResolvedPoint { document: 2200, scalar: 2187, utf16: 2199 }, head: ResolvedPoint { document: 2200, scalar: 2187, utf16: 2199 } }) undo=true redo=false",
    "bold state=2c84ffac1ac15f005394fcd50d947ae7f41f7a9b7980d1a8f40a984ed4f9bd4d peer=2c84ffac1ac15f005394fcd50d947ae7f41f7a9b7980d1a8f40a984ed4f9bd4d json=a06edd5fde723055d7081278af794434e00278057b8f6f52d54049fd977e2e5d selection=Some(Text { anchor: ResolvedPoint { document: 2197, scalar: 2184, utf16: 2196 }, head: ResolvedPoint { document: 2206, scalar: 2193, utf16: 2205 } }) undo=true redo=false",
    "split state=c9c0a7615d6fd6933a39d46bfc90ab7b5f78cc968f1d5e5784ca99be35813a3f peer=c9c0a7615d6fd6933a39d46bfc90ab7b5f78cc968f1d5e5784ca99be35813a3f json=46a63b1a5a68c48e0e1e21a0656f208a51c1b98f90ebd1996fa05da0599825c7 selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2203, scalar: 2189, utf16: 2201 } }) undo=true redo=false",
    "paste state=084e5264d74b4a6a90b7a087ca16babdd50aac68594cdac29e93cfdeeb8bca0d peer=084e5264d74b4a6a90b7a087ca16babdd50aac68594cdac29e93cfdeeb8bca0d json=bafbef5c0c7b43d127b8a26f5d9a3f4ed4cad1cb0d586b55c05effaeca7d57a3 selection=Some(Text { anchor: ResolvedPoint { document: 2215, scalar: 2201, utf16: 2213 }, head: ResolvedPoint { document: 2215, scalar: 2201, utf16: 2213 } }) undo=true redo=false",
    "undo 0 state=a3985efe19ff82482bf632fbd0fd3a489e37ac5fd14499d435b37d20d060b7e3 peer=a3985efe19ff82482bf632fbd0fd3a489e37ac5fd14499d435b37d20d060b7e3 json=46a63b1a5a68c48e0e1e21a0656f208a51c1b98f90ebd1996fa05da0599825c7 selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2203, scalar: 2189, utf16: 2201 } }) undo=true redo=true",
    "undo 1 state=208e20c404189db8404387dd81536b4e69f8efeef3a2ebd1ed3962acf97f0aec peer=208e20c404189db8404387dd81536b4e69f8efeef3a2ebd1ed3962acf97f0aec json=a06edd5fde723055d7081278af794434e00278057b8f6f52d54049fd977e2e5d selection=Some(Text { anchor: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 }, head: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 } }) undo=true redo=true",
    "undo 2 state=6dc3c0f4d645b45c6913f5fe1470d72d863e94ad9708385cce8d031cd6de10cc peer=6dc3c0f4d645b45c6913f5fe1470d72d863e94ad9708385cce8d031cd6de10cc json=dbb76de6c14119ffef3cfaaf4dc51334b7534104e7b966d775224071cce7a050 selection=Some(Text { anchor: ResolvedPoint { document: 2197, scalar: 2184, utf16: 2196 }, head: ResolvedPoint { document: 2206, scalar: 2193, utf16: 2205 } }) undo=true redo=true",
    "undo 3 state=37cd1d79aeb5f6f6e5b3b377bb841f01833c6b0be8a4821887bd7ecccd379779 peer=20e1c0a71ac4af52bcb67c17a78fc5b39bd252b5be3c25ae03fd11fe56e1bf01 json=4e3e0760c7956bdc50352ba44104df91d596dcea5c93297fcde2f8d0819b8f12 selection=Some(Text { anchor: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 }, head: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 } }) undo=true redo=true",
    "undo 4 state=55362f747dd08991a658a1a2e6859e97cf8c4bd6072e37c88308810f930d6c10 peer=3788f5d68274c8b2afd1d889f1d05090e0c4f48dbe637352edb2da866655b5bd json=e2bd7d95272c5ed7dcb86e613902b2e8d57cdad819051dbf24303e96e24409f9 selection=Some(Text { anchor: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 } }) undo=true redo=true",
    "undo 5 state=937cf54ed47fd75ed094cd82472744091cb46850eec0132cd700635abfafa9c4 peer=937cf54ed47fd75ed094cd82472744091cb46850eec0132cd700635abfafa9c4 json=734ddb589b4e124e702dd0b08ad291577f6904d74ef3568aaa419064c03b652f selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 }, head: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 } }) undo=true redo=true",
    "undo 6 state=98f4cad5d3357a637a068ea80cf78407d9d450e8eec5006e2eccd29060920649 peer=98f4cad5d3357a637a068ea80cf78407d9d450e8eec5006e2eccd29060920649 json=e2bd7d95272c5ed7dcb86e613902b2e8d57cdad819051dbf24303e96e24409f9 selection=Some(Text { anchor: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 } }) undo=true redo=true",
    "undo 7 state=7b61763d48f0f3b7dcd6dbb5e8f066f66736bc883fdc7f3894773e55469ba88b peer=7b61763d48f0f3b7dcd6dbb5e8f066f66736bc883fdc7f3894773e55469ba88b json=3e0843ceb012b4b6077a9e3ac6b716a565fd45f9dd576637beff4b1f74236ad4 selection=Some(Text { anchor: ResolvedPoint { document: 1, scalar: 0, utf16: 0 }, head: ResolvedPoint { document: 1, scalar: 0, utf16: 0 } }) undo=true redo=true",
    "undo 8 state=f0fc939315ab95b1bf572e56021fca93e598c729859f101e421cb531411fb445 peer=f0fc939315ab95b1bf572e56021fca93e598c729859f101e421cb531411fb445 json=ac3a5945522a3603da9e265f0dd20b249ac3e48150f547b86d8dfe9f84dcdc71 selection=Some(Text { anchor: ResolvedPoint { document: 1, scalar: 0, utf16: 0 }, head: ResolvedPoint { document: 1, scalar: 0, utf16: 0 } }) undo=false redo=true",
    "undo 9 state=f0fc939315ab95b1bf572e56021fca93e598c729859f101e421cb531411fb445 peer=f0fc939315ab95b1bf572e56021fca93e598c729859f101e421cb531411fb445 json=ac3a5945522a3603da9e265f0dd20b249ac3e48150f547b86d8dfe9f84dcdc71 selection=Some(Text { anchor: ResolvedPoint { document: 1, scalar: 0, utf16: 0 }, head: ResolvedPoint { document: 1, scalar: 0, utf16: 0 } }) undo=false redo=true",
    "redo 0 state=f32deee52bd66e73b3ae4b462930fa0c5f225be948a579e7083e1fac6a7332b0 peer=f32deee52bd66e73b3ae4b462930fa0c5f225be948a579e7083e1fac6a7332b0 json=3e0843ceb012b4b6077a9e3ac6b716a565fd45f9dd576637beff4b1f74236ad4 selection=Some(Text { anchor: ResolvedPoint { document: 1, scalar: 0, utf16: 0 }, head: ResolvedPoint { document: 1, scalar: 0, utf16: 0 } }) undo=true redo=true",
    "redo 1 state=8df3eac94e1df0b46b0db0171dbe340d60abf4b94f45966b2b6f8f8f44f6e235 peer=8df3eac94e1df0b46b0db0171dbe340d60abf4b94f45966b2b6f8f8f44f6e235 json=e2bd7d95272c5ed7dcb86e613902b2e8d57cdad819051dbf24303e96e24409f9 selection=Some(Text { anchor: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 } }) undo=true redo=true",
    "redo 2 state=67b06f187dd01a55f555a7f963da2d954a7f2f4066ed3bd5424d90b729c6abed peer=67b06f187dd01a55f555a7f963da2d954a7f2f4066ed3bd5424d90b729c6abed json=734ddb589b4e124e702dd0b08ad291577f6904d74ef3568aaa419064c03b652f selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 }, head: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 } }) undo=true redo=true",
    "edit after redo state=04c754a7f7f58db02898275a3f81a674a9f01a26162b2b44934f2223ace11418 peer=04c754a7f7f58db02898275a3f81a674a9f01a26162b2b44934f2223ace11418 json=f9bfbeacf1b123c58eaeee40e5fccdad51b2e1acdbd9095f681c512aa3ed30cd selection=Some(Text { anchor: ResolvedPoint { document: 2204, scalar: 2191, utf16: 2203 }, head: ResolvedPoint { document: 2204, scalar: 2191, utf16: 2203 } }) undo=true redo=false",
    "undo after edit state=259f606cf1c0df450f483248b19fea4cb22c1c92d64f5a6ccf35751d78549342 peer=259f606cf1c0df450f483248b19fea4cb22c1c92d64f5a6ccf35751d78549342 json=734ddb589b4e124e702dd0b08ad291577f6904d74ef3568aaa419064c03b652f selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 }, head: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 } }) undo=true redo=true",
    "second undo after edit state=b946aef2e48332e49aa3e1c7918bc388d6ce052162d04d7136771241bc0f6507 peer=b946aef2e48332e49aa3e1c7918bc388d6ce052162d04d7136771241bc0f6507 json=e2bd7d95272c5ed7dcb86e613902b2e8d57cdad819051dbf24303e96e24409f9 selection=Some(Text { anchor: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 } }) undo=true redo=true",
    "redo after edit state=7cfbab603eb5b0a9344d0fdbb7b33dd45fe41852ed3a8a5610615c2c6b9acebf peer=842f67f13db4cfeaa263257b1336ae332769efeddf575fa424fc5b17b40ecf9e json=734ddb589b4e124e702dd0b08ad291577f6904d74ef3568aaa419064c03b652f selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 }, head: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 } }) undo=true redo=true",
];

const SNAPSHOT_EXCLUDING_TRANSCRIPT: &[&str] = &[
    "import state=93f359d4e1f071f003972e9228b5a01330e5234bc05f4266b7356b40b3e3b604 peer=93f359d4e1f071f003972e9228b5a01330e5234bc05f4266b7356b40b3e3b604 json=ac3a5945522a3603da9e265f0dd20b249ac3e48150f547b86d8dfe9f84dcdc71 selection=Some(Text { anchor: ResolvedPoint { document: 1, scalar: 0, utf16: 0 }, head: ResolvedPoint { document: 1, scalar: 0, utf16: 0 } }) undo=false redo=false",
    "load state=895db2cd23d75f2823b373908d0e3f51f4199a084cbc575da3ac24187f0868b6 peer=895db2cd23d75f2823b373908d0e3f51f4199a084cbc575da3ac24187f0868b6 json=3e0843ceb012b4b6077a9e3ac6b716a565fd45f9dd576637beff4b1f74236ad4 selection=Some(Text { anchor: ResolvedPoint { document: 1, scalar: 0, utf16: 0 }, head: ResolvedPoint { document: 1, scalar: 0, utf16: 0 } }) undo=true redo=false",
    "burst 0 state=8bc772071536ef70a3aaab418bc7b4ccab6d6b77e84d211d25c0e7071350d4de peer=8bc772071536ef70a3aaab418bc7b4ccab6d6b77e84d211d25c0e7071350d4de json=4724c4d0f370eb27e50d1384b04ada148bea4b841d07ca664f3d770fad42770a selection=Some(Text { anchor: ResolvedPoint { document: 2198, scalar: 2185, utf16: 2197 }, head: ResolvedPoint { document: 2198, scalar: 2185, utf16: 2197 } }) undo=true redo=false",
    "burst 1 state=8c8c47a97cf86a2724796339f03bf683df0e3317d763a1a4581f5ea765c84e32 peer=8c8c47a97cf86a2724796339f03bf683df0e3317d763a1a4581f5ea765c84e32 json=fe4470945809bda6e1e337c8775018f509611b87bb0352c6aabed329c6485951 selection=Some(Text { anchor: ResolvedPoint { document: 2199, scalar: 2186, utf16: 2198 }, head: ResolvedPoint { document: 2199, scalar: 2186, utf16: 2198 } }) undo=true redo=false",
    "burst 2 state=de9d63a41b835733e97a69b2c987e2ed530c169be71367134ffaaa81834de9ea peer=de9d63a41b835733e97a69b2c987e2ed530c169be71367134ffaaa81834de9ea json=dbb76de6c14119ffef3cfaaf4dc51334b7534104e7b966d775224071cce7a050 selection=Some(Text { anchor: ResolvedPoint { document: 2200, scalar: 2187, utf16: 2199 }, head: ResolvedPoint { document: 2200, scalar: 2187, utf16: 2199 } }) undo=true redo=false",
    "burst 3 state=c9bd41a3e10f86b92a3e0f1289aadc2c7e0eda42734b41d531a6405cde18d7fd peer=c9bd41a3e10f86b92a3e0f1289aadc2c7e0eda42734b41d531a6405cde18d7fd json=4e3e0760c7956bdc50352ba44104df91d596dcea5c93297fcde2f8d0819b8f12 selection=Some(Text { anchor: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 }, head: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 } }) undo=true redo=false",
    "burst 4 state=4729a610533727355823a564e1c333ceaa8fec883aa55223c297dd11a0f90d3d peer=4729a610533727355823a564e1c333ceaa8fec883aa55223c297dd11a0f90d3d json=e2bd7d95272c5ed7dcb86e613902b2e8d57cdad819051dbf24303e96e24409f9 selection=Some(Text { anchor: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 } }) undo=true redo=false",
    "bounded insert state=05ebe697e951df2a7d3f86148b74c0c723585c1cbb8471518826ad0ee4c9af9f peer=05ebe697e951df2a7d3f86148b74c0c723585c1cbb8471518826ad0ee4c9af9f json=734ddb589b4e124e702dd0b08ad291577f6904d74ef3568aaa419064c03b652f selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 }, head: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 } }) undo=true redo=false",
    "delete 0 state=1dc9fa34c95b663cca882b0f09b01ba38353d14de2e3de78c174cab15a8b364b peer=1dc9fa34c95b663cca882b0f09b01ba38353d14de2e3de78c174cab15a8b364b json=e2bd7d95272c5ed7dcb86e613902b2e8d57cdad819051dbf24303e96e24409f9 selection=Some(Text { anchor: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 } }) undo=true redo=false",
    "delete 1 state=fa86864830ed0a36b939405570760dab1fa5a6a4dd65dd0859ad85e9dd12ba9a peer=fa86864830ed0a36b939405570760dab1fa5a6a4dd65dd0859ad85e9dd12ba9a json=4e3e0760c7956bdc50352ba44104df91d596dcea5c93297fcde2f8d0819b8f12 selection=Some(Text { anchor: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 }, head: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 } }) undo=true redo=false",
    "delete 2 state=15a0e520a07e6fcf5041eaa4538955c58877f4a9e6052e866b21c90b0a4f6eb4 peer=15a0e520a07e6fcf5041eaa4538955c58877f4a9e6052e866b21c90b0a4f6eb4 json=dbb76de6c14119ffef3cfaaf4dc51334b7534104e7b966d775224071cce7a050 selection=Some(Text { anchor: ResolvedPoint { document: 2200, scalar: 2187, utf16: 2199 }, head: ResolvedPoint { document: 2200, scalar: 2187, utf16: 2199 } }) undo=true redo=false",
    "bold state=2c84ffac1ac15f005394fcd50d947ae7f41f7a9b7980d1a8f40a984ed4f9bd4d peer=2c84ffac1ac15f005394fcd50d947ae7f41f7a9b7980d1a8f40a984ed4f9bd4d json=a06edd5fde723055d7081278af794434e00278057b8f6f52d54049fd977e2e5d selection=Some(Text { anchor: ResolvedPoint { document: 2197, scalar: 2184, utf16: 2196 }, head: ResolvedPoint { document: 2206, scalar: 2193, utf16: 2205 } }) undo=true redo=false",
    "split state=c9c0a7615d6fd6933a39d46bfc90ab7b5f78cc968f1d5e5784ca99be35813a3f peer=c9c0a7615d6fd6933a39d46bfc90ab7b5f78cc968f1d5e5784ca99be35813a3f json=46a63b1a5a68c48e0e1e21a0656f208a51c1b98f90ebd1996fa05da0599825c7 selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2203, scalar: 2189, utf16: 2201 } }) undo=true redo=false",
    "paste state=084e5264d74b4a6a90b7a087ca16babdd50aac68594cdac29e93cfdeeb8bca0d peer=084e5264d74b4a6a90b7a087ca16babdd50aac68594cdac29e93cfdeeb8bca0d json=bafbef5c0c7b43d127b8a26f5d9a3f4ed4cad1cb0d586b55c05effaeca7d57a3 selection=Some(Text { anchor: ResolvedPoint { document: 2215, scalar: 2201, utf16: 2213 }, head: ResolvedPoint { document: 2215, scalar: 2201, utf16: 2213 } }) undo=true redo=false",
    "undo 0 state=a3985efe19ff82482bf632fbd0fd3a489e37ac5fd14499d435b37d20d060b7e3 peer=a3985efe19ff82482bf632fbd0fd3a489e37ac5fd14499d435b37d20d060b7e3 json=46a63b1a5a68c48e0e1e21a0656f208a51c1b98f90ebd1996fa05da0599825c7 selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2203, scalar: 2189, utf16: 2201 } }) undo=true redo=true",
    "undo 1 state=208e20c404189db8404387dd81536b4e69f8efeef3a2ebd1ed3962acf97f0aec peer=208e20c404189db8404387dd81536b4e69f8efeef3a2ebd1ed3962acf97f0aec json=a06edd5fde723055d7081278af794434e00278057b8f6f52d54049fd977e2e5d selection=Some(Text { anchor: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 }, head: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 } }) undo=true redo=true",
    "undo 2 state=6dc3c0f4d645b45c6913f5fe1470d72d863e94ad9708385cce8d031cd6de10cc peer=6dc3c0f4d645b45c6913f5fe1470d72d863e94ad9708385cce8d031cd6de10cc json=dbb76de6c14119ffef3cfaaf4dc51334b7534104e7b966d775224071cce7a050 selection=Some(Text { anchor: ResolvedPoint { document: 2197, scalar: 2184, utf16: 2196 }, head: ResolvedPoint { document: 2206, scalar: 2193, utf16: 2205 } }) undo=true redo=true",
    "undo 3 state=37cd1d79aeb5f6f6e5b3b377bb841f01833c6b0be8a4821887bd7ecccd379779 peer=20e1c0a71ac4af52bcb67c17a78fc5b39bd252b5be3c25ae03fd11fe56e1bf01 json=4e3e0760c7956bdc50352ba44104df91d596dcea5c93297fcde2f8d0819b8f12 selection=Some(Text { anchor: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 }, head: ResolvedPoint { document: 2201, scalar: 2188, utf16: 2200 } }) undo=true redo=true",
    "undo 4 state=55362f747dd08991a658a1a2e6859e97cf8c4bd6072e37c88308810f930d6c10 peer=3788f5d68274c8b2afd1d889f1d05090e0c4f48dbe637352edb2da866655b5bd json=e2bd7d95272c5ed7dcb86e613902b2e8d57cdad819051dbf24303e96e24409f9 selection=Some(Text { anchor: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 } }) undo=true redo=true",
    "undo 5 state=937cf54ed47fd75ed094cd82472744091cb46850eec0132cd700635abfafa9c4 peer=937cf54ed47fd75ed094cd82472744091cb46850eec0132cd700635abfafa9c4 json=734ddb589b4e124e702dd0b08ad291577f6904d74ef3568aaa419064c03b652f selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 }, head: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 } }) undo=true redo=true",
    "undo 6 state=98f4cad5d3357a637a068ea80cf78407d9d450e8eec5006e2eccd29060920649 peer=98f4cad5d3357a637a068ea80cf78407d9d450e8eec5006e2eccd29060920649 json=e2bd7d95272c5ed7dcb86e613902b2e8d57cdad819051dbf24303e96e24409f9 selection=Some(Text { anchor: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 } }) undo=true redo=true",
    "undo 7 state=7b61763d48f0f3b7dcd6dbb5e8f066f66736bc883fdc7f3894773e55469ba88b peer=7b61763d48f0f3b7dcd6dbb5e8f066f66736bc883fdc7f3894773e55469ba88b json=3e0843ceb012b4b6077a9e3ac6b716a565fd45f9dd576637beff4b1f74236ad4 selection=Some(Text { anchor: ResolvedPoint { document: 1, scalar: 0, utf16: 0 }, head: ResolvedPoint { document: 1, scalar: 0, utf16: 0 } }) undo=true redo=true",
    "undo 8 state=f0fc939315ab95b1bf572e56021fca93e598c729859f101e421cb531411fb445 peer=f0fc939315ab95b1bf572e56021fca93e598c729859f101e421cb531411fb445 json=ac3a5945522a3603da9e265f0dd20b249ac3e48150f547b86d8dfe9f84dcdc71 selection=Some(Text { anchor: ResolvedPoint { document: 1, scalar: 0, utf16: 0 }, head: ResolvedPoint { document: 1, scalar: 0, utf16: 0 } }) undo=false redo=true",
    "undo 9 state=f0fc939315ab95b1bf572e56021fca93e598c729859f101e421cb531411fb445 peer=f0fc939315ab95b1bf572e56021fca93e598c729859f101e421cb531411fb445 json=ac3a5945522a3603da9e265f0dd20b249ac3e48150f547b86d8dfe9f84dcdc71 selection=Some(Text { anchor: ResolvedPoint { document: 1, scalar: 0, utf16: 0 }, head: ResolvedPoint { document: 1, scalar: 0, utf16: 0 } }) undo=false redo=true",
    "redo 0 state=f32deee52bd66e73b3ae4b462930fa0c5f225be948a579e7083e1fac6a7332b0 peer=f32deee52bd66e73b3ae4b462930fa0c5f225be948a579e7083e1fac6a7332b0 json=3e0843ceb012b4b6077a9e3ac6b716a565fd45f9dd576637beff4b1f74236ad4 selection=Some(Text { anchor: ResolvedPoint { document: 1, scalar: 0, utf16: 0 }, head: ResolvedPoint { document: 1, scalar: 0, utf16: 0 } }) undo=true redo=true",
    "redo 1 state=8df3eac94e1df0b46b0db0171dbe340d60abf4b94f45966b2b6f8f8f44f6e235 peer=8df3eac94e1df0b46b0db0171dbe340d60abf4b94f45966b2b6f8f8f44f6e235 json=e2bd7d95272c5ed7dcb86e613902b2e8d57cdad819051dbf24303e96e24409f9 selection=Some(Text { anchor: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 } }) undo=true redo=true",
    "redo 2 state=67b06f187dd01a55f555a7f963da2d954a7f2f4066ed3bd5424d90b729c6abed peer=67b06f187dd01a55f555a7f963da2d954a7f2f4066ed3bd5424d90b729c6abed json=734ddb589b4e124e702dd0b08ad291577f6904d74ef3568aaa419064c03b652f selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 }, head: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 } }) undo=true redo=true",
    "edit after redo state=04c754a7f7f58db02898275a3f81a674a9f01a26162b2b44934f2223ace11418 peer=04c754a7f7f58db02898275a3f81a674a9f01a26162b2b44934f2223ace11418 json=f9bfbeacf1b123c58eaeee40e5fccdad51b2e1acdbd9095f681c512aa3ed30cd selection=Some(Text { anchor: ResolvedPoint { document: 2204, scalar: 2191, utf16: 2203 }, head: ResolvedPoint { document: 2204, scalar: 2191, utf16: 2203 } }) undo=true redo=false",
    "undo after edit state=259f606cf1c0df450f483248b19fea4cb22c1c92d64f5a6ccf35751d78549342 peer=259f606cf1c0df450f483248b19fea4cb22c1c92d64f5a6ccf35751d78549342 json=734ddb589b4e124e702dd0b08ad291577f6904d74ef3568aaa419064c03b652f selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 }, head: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 } }) undo=true redo=true",
    "second undo after edit state=b946aef2e48332e49aa3e1c7918bc388d6ce052162d04d7136771241bc0f6507 peer=b946aef2e48332e49aa3e1c7918bc388d6ce052162d04d7136771241bc0f6507 json=e2bd7d95272c5ed7dcb86e613902b2e8d57cdad819051dbf24303e96e24409f9 selection=Some(Text { anchor: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 }, head: ResolvedPoint { document: 2202, scalar: 2189, utf16: 2201 } }) undo=true redo=true",
    "redo after edit state=7cfbab603eb5b0a9344d0fdbb7b33dd45fe41852ed3a8a5610615c2c6b9acebf peer=842f67f13db4cfeaa263257b1336ae332769efeddf575fa424fc5b17b40ecf9e json=734ddb589b4e124e702dd0b08ad291577f6904d74ef3568aaa419064c03b652f selection=Some(Text { anchor: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 }, head: ResolvedPoint { document: 2203, scalar: 2190, utf16: 2202 } }) undo=true redo=true",
];

#[test]
fn history_replay_and_remote_replay_transcripts_match_the_recorded_implementation() {
    for (name, limits, retains_document_snapshots, expected) in [
        (
            "default limits",
            crate::yrs_engine::EditingLimits::default(),
            true,
            DEFAULT_LIMIT_TRANSCRIPT,
        ),
        (
            "document snapshots excluded",
            crate::yrs_engine::EditingLimits {
                max_derived_output_bytes: SNAPSHOT_EXCLUDING_METADATA_LIMIT,
                ..crate::yrs_engine::EditingLimits::default()
            },
            false,
            SNAPSHOT_EXCLUDING_TRANSCRIPT,
        ),
    ] {
        let actual = history_transcript(limits, retains_document_snapshots);
        assert_eq!(
            actual,
            expected.iter().map(|line| (*line).to_owned()).collect::<Vec<_>>(),
            "{name}: transcript changed:\n{}",
            actual.join("\n")
        );
    }
}
