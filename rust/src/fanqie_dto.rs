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

#[derive(Debug, Clone)]
pub struct FanqieHistoryPageDto {
    pub records_json: String,
    pub has_more: bool,
    pub next_offset: i64,
    pub oldest_timestamp: i64,
    pub source_count: u32,
    pub skipped: u32,
}

#[derive(Debug, Clone)]
pub struct FanqieHistoryPreviewDto {
    pub records_json: String,
    pub source_count: u32,
    pub duplicate_count: u32,
    pub skipped: u32,
}

#[derive(Debug, Clone)]
pub struct CaptureIdentitiesDto {
    pub books_by_type_json: String,
    pub folders: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct LocalProxyCandidateDto {
    pub url: String,
    pub label: String,
}

#[derive(Debug, Clone)]
pub struct FanqieFolderDto {
    pub id: String,
    pub name: String,
    pub item_count: i64,
}

#[derive(Debug, Clone)]
pub struct FanqieSessionUpdateDto {
    pub device_id: Option<String>,
    pub x_tt_token: Option<String>,
}

#[derive(Debug, Clone)]
pub struct FanqiePushResultDto {
    pub added: u32,
    pub removed: u32,
    pub failed_add_ids: Vec<String>,
    pub failed_remove_ids: Vec<String>,
    pub device_id: Option<String>,
    pub x_tt_token: Option<String>,
}

#[derive(Debug, Clone)]
pub struct FanqieFoldersResultDto {
    pub folders: Vec<FanqieFolderDto>,
    pub device_id: Option<String>,
    pub x_tt_token: Option<String>,
}

#[derive(Debug, Clone)]
pub struct FanqieFolderCreateResultDto {
    pub id: Option<String>,
    pub error: Option<String>,
    pub device_id: Option<String>,
    pub x_tt_token: Option<String>,
}

#[derive(Debug, Clone)]
pub struct FanqieCountResultDto {
    pub count: u32,
    pub device_id: Option<String>,
    pub x_tt_token: Option<String>,
}
