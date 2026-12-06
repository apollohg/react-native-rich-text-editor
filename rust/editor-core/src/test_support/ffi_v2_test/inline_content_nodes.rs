use crate::test_support::prose_corpus::{
    ProseCorpus, ProseSize, LARGE_PROSE, MEDIUM_PROSE, PROSE_CORPUS_SIZES, PROSE_TITLE_PREFIX,
    SMALL_PROSE, VERY_LARGE_PROSE,
};
use sha2::{Digest, Sha256};

const PINNED_RENDER_SHA256: [(ProseSize, &str); 4] = [
    (
        SMALL_PROSE,
        "5c684c5bae4473400307ead48498ac92409ea2143d99d86d877ac2777d14af26",
    ),
    (
        MEDIUM_PROSE,
        "ac3e8fc58f14c95e015747ba757e050623a82040554d768bd10502294a48a531",
    ),
    (
        LARGE_PROSE,
        "cb23b8a3d354e23b4adefd4bbcfaf06c2e67f759bc79f3ade96fe752dccd5e13",
    ),
    (
        VERY_LARGE_PROSE,
        "d4255e7ebf1ff72b4e385ff964bab50a6a0640cb4d8bbcc226c3ba4e62b3df9f",
    ),
];

fn render_blocks_sha256(size: ProseSize) -> String {
    let id = create_handle(json!({
        "initialization": {
            "type": "localJson",
            "json": ProseCorpus::new(PROSE_TITLE_PREFIX, size).document_json(),
        }
    }));
    let render_blocks = render_of(&id)["renderBlocks"].take();
    destroy_handle(&id);
    assert!(
        render_blocks
            .as_array()
            .is_some_and(|blocks| !blocks.is_empty()),
        "render update carries renderBlocks for prose corpus {}",
        size.0
    );
    format!("{:x}", Sha256::digest(render_blocks.to_string().as_bytes()))
}

#[test]
fn render_output_for_the_prose_corpus_is_pinned() {
    assert_eq!(PINNED_RENDER_SHA256.len(), PROSE_CORPUS_SIZES.len());
    for size in PROSE_CORPUS_SIZES {
        let (_, pinned) = PINNED_RENDER_SHA256
            .iter()
            .find(|(pinned_size, _)| *pinned_size == size)
            .unwrap_or_else(|| panic!("no pinned digest for {size:?}"));
        assert_eq!(
            render_blocks_sha256(size),
            *pinned,
            "renderBlocks digest changed for prose corpus {}",
            size.0
        );
    }
}
