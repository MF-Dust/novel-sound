#[derive(Debug, Clone)]
pub struct FanqieRedactResultDto {
    pub redacted_json: String,
    pub redacted_fields: u32,
}

#[derive(Debug, Clone)]
pub struct FanqieImportPreviewDto {
    pub records_json: String,
    pub matched: u32,
    pub unresolved: u32,
    pub skipped: u32,
    pub received: u32,
    pub failed: u32,
    pub shelf_ids: Vec<String>,
    pub shelf_group_names: Vec<String>,
    pub shelf_book_groups_json: String,
    pub has_shelf_source: bool,
    pub shelf_source_failed: bool,
}
