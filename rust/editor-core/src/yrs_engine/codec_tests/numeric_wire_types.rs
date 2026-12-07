const LIB0_BIGINT_TAG: u8 = 122;
const LIB0_FLOAT64_TAG: u8 = 123;
const LIB0_FLOAT32_TAG: u8 = 124;
const LIB0_INTEGER_TAG: u8 = 125;
const SINGLE_ANY_CONTENT_LENGTH: u8 = 1;
const NUMERIC_ATTRIBUTE_KEY: &str = "width";
const IMAGE_SOURCE: &str = "https://example.test/image.png";
const LARGEST_LIB0_INTEGER_MAGNITUDE: i64 = 0x7FFF_FFFF;
const FIRST_MAGNITUDE_BEYOND_LIB0_INTEGER: i64 = LARGEST_LIB0_INTEGER_MAGNITUDE + 1;
const LARGEST_SAFE_JS_INTEGER: i64 = (1_i64 << 53) - 1;

fn image_document_with_width(width: Value) -> Value {
    json!({
        "type": "doc",
        "content": [{
            "type": "image",
            "attrs": { "src": IMAGE_SOURCE, NUMERIC_ATTRIBUTE_KEY: width }
        }]
    })
}

fn encoded_attribute_value<'update>(update: &'update [u8], key: &str) -> &'update [u8] {
    let mut prefix = vec![u8::try_from(key.len()).unwrap()];
    prefix.extend_from_slice(key.as_bytes());
    prefix.push(SINGLE_ANY_CONTENT_LENGTH);
    let positions = update
        .windows(prefix.len())
        .enumerate()
        .filter(|(_, window)| *window == prefix.as_slice())
        .map(|(position, _)| position + prefix.len())
        .collect::<Vec<_>>();
    assert_eq!(
        positions.len(),
        1,
        "expected one encoded {key:?} attribute item in update {update:02x?}"
    );
    &update[positions[0]..]
}

fn encode_image_document(document: &Value) -> (Vec<u8>, Value) {
    let schema = tiptap_schema();
    let limits = ResourceLimits::default();
    let codec = YrsDocumentCodec::new(&schema, &limits);
    let doc = utf16_doc();
    let mut txn = doc.transact_mut();
    let fragment = txn.get_or_insert_xml_fragment("prosemirror");
    codec
        .apply_json(&fragment, &mut txn, &empty_json("doc"), document)
        .unwrap();
    let local_read = codec.read_json(&fragment, &txn).unwrap();
    (
        txn.encode_state_as_update_v1(&yrs::StateVector::default()),
        local_read,
    )
}

fn read_image_document(update: &[u8]) -> (Value, Doc) {
    use yrs::updates::decoder::Decode;
    let schema = tiptap_schema();
    let limits = ResourceLimits::default();
    let codec = YrsDocumentCodec::new(&schema, &limits);
    let doc = utf16_doc();
    doc.transact_mut()
        .apply_update(yrs::Update::decode_v1(update).unwrap())
        .unwrap();
    let read = {
        let txn = doc.transact();
        let fragment = txn.get_xml_fragment("prosemirror").unwrap();
        codec.read_json(&fragment, &txn).unwrap()
    };
    (read, doc)
}

#[test]
fn native_numeric_attributes_use_the_lib0_encoding_javascript_writes() {
    let cases: [(&str, Value, u8, &[u8]); 11] = [
        ("whole number", json!(9), LIB0_INTEGER_TAG, &[0x09]),
        ("negative whole number", json!(-42), LIB0_INTEGER_TAG, &[0x6a]),
        (
            "largest 31-bit magnitude",
            json!(LARGEST_LIB0_INTEGER_MAGNITUDE),
            LIB0_INTEGER_TAG,
            &[0xbf, 0xff, 0xff, 0xff, 0x0f],
        ),
        (
            "largest negative 31-bit magnitude",
            json!(-LARGEST_LIB0_INTEGER_MAGNITUDE),
            LIB0_INTEGER_TAG,
            &[0xff, 0xff, 0xff, 0xff, 0x0f],
        ),
        (
            "float32-exact integer beyond 31 bits",
            json!(FIRST_MAGNITUDE_BEYOND_LIB0_INTEGER),
            LIB0_FLOAT32_TAG,
            &[0x4f, 0x00, 0x00, 0x00],
        ),
        (
            "negative float32-exact integer beyond 31 bits",
            json!(-FIRST_MAGNITUDE_BEYOND_LIB0_INTEGER),
            LIB0_FLOAT32_TAG,
            &[0xcf, 0x00, 0x00, 0x00],
        ),
        (
            "integer beyond 31 bits",
            json!(FIRST_MAGNITUDE_BEYOND_LIB0_INTEGER + 1),
            LIB0_FLOAT64_TAG,
            &[0x41, 0xe0, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00],
        ),
        (
            "negative integer beyond 31 bits",
            json!(-(FIRST_MAGNITUDE_BEYOND_LIB0_INTEGER + 1)),
            LIB0_FLOAT64_TAG,
            &[0xc1, 0xe0, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00],
        ),
        (
            "largest safe JavaScript integer",
            json!(LARGEST_SAFE_JS_INTEGER),
            LIB0_FLOAT64_TAG,
            &[0x43, 0x3f, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff],
        ),
        (
            "float32-exact fraction",
            json!(2.5),
            LIB0_FLOAT32_TAG,
            &[0x40, 0x20, 0x00, 0x00],
        ),
        (
            "float64 fraction",
            json!(0.1),
            LIB0_FLOAT64_TAG,
            &[0x3f, 0xb9, 0x99, 0x99, 0x99, 0x99, 0x99, 0x9a],
        ),
    ];
    for (name, width, expected_tag, expected_payload) in cases {
        let (update, local_read) = encode_image_document(&image_document_with_width(width.clone()));
        let encoded = encoded_attribute_value(&update, NUMERIC_ATTRIBUTE_KEY);
        let written = &encoded[..1 + expected_payload.len()];
        println!("{name}: {width} encoded as {written:02x?}");
        assert_ne!(
            encoded[0], LIB0_BIGINT_TAG,
            "{name}: {width} must never reach JavaScript as a BigInt"
        );
        assert_eq!(
            encoded[0], expected_tag,
            "{name}: {width} must use the lib0 wire type JavaScript writes, got {written:02x?}"
        );
        assert_eq!(
            &encoded[1..=expected_payload.len()],
            expected_payload,
            "{name}: {width} payload must match JavaScript lib0 byte for byte"
        );
        let (read, _) = read_image_document(&update);
        let read_width = &read["content"][0]["attrs"][NUMERIC_ATTRIBUTE_KEY];
        assert_eq!(
            read, local_read,
            "{name}: {width} must project the same on the writer and on a peer decoding its update"
        );
        assert!(
            crate::schema::json_projection_values_equal(read_width, &width),
            "{name}: {width} must read back as the same number, got {read_width}"
        );
        if expected_tag == LIB0_INTEGER_TAG {
            assert_eq!(
                read_width, &width,
                "{name}: a lib0 integer must read back as a JSON integer"
            );
        }
    }
}

#[test]
fn documents_storing_whole_numbers_as_float32_keep_reading_back() {
    let doc = utf16_doc();
    {
        let mut txn = doc.transact_mut();
        let fragment = txn.get_or_insert_xml_fragment("prosemirror");
        let image = fragment.push_back(&mut txn, XmlElementPrelim::empty("image"));
        image.insert_attribute(&mut txn, "src", Any::from(IMAGE_SOURCE));
        image.insert_attribute(&mut txn, NUMERIC_ATTRIBUTE_KEY, Any::from(9.0));
    }
    let update = doc
        .transact()
        .encode_state_as_update_v1(&yrs::StateVector::default());
    let encoded = encoded_attribute_value(&update, NUMERIC_ATTRIBUTE_KEY);
    assert_eq!(
        encoded[0], LIB0_FLOAT32_TAG,
        "the legacy fixture must hold a float32 whole number, got {:02x?}",
        &encoded[..5]
    );

    let (read, stored) = read_image_document(&update);
    let width = &read["content"][0]["attrs"][NUMERIC_ATTRIBUTE_KEY];
    assert_eq!(width.as_f64(), Some(9.0), "legacy width read back as {read}");
    let schema = tiptap_schema();
    let limits = ResourceLimits::default();
    let codec = YrsDocumentCodec::new(&schema, &limits);
    let txn = stored.transact();
    let fragment = txn.get_xml_fragment("prosemirror").unwrap();
    let mut expected = read.clone();
    expected["content"][0]["attrs"][NUMERIC_ATTRIBUTE_KEY] = json!(9);
    assert!(
        codec
            .matches_validated_json_with_lookup(&fragment, &txn, &expected)
            .0
            .unwrap(),
        "a float32 whole number must still match its integer projection {expected}"
    );
}
