use std::collections::HashMap;
use std::fs;
use std::path::Path;

use jsonschema::JSONSchema;

use crate::types::{CoreError, ToolCall, ToolDefinition};

const EMBEDDED_TOOLS_SCHEMA: &str = include_str!("../../../schemas/tools_schema.json");
const EMBEDDED_SYSTEM_PROMPT: &str = include_str!("../../../schemas/system_prompt.txt");

pub struct ToolRegistry {
    definitions: Vec<ToolDefinition>,
    by_name: HashMap<String, usize>,
    validators: HashMap<String, JSONSchema>,
}

impl ToolRegistry {
    pub fn load_embedded() -> Result<Self, CoreError> {
        Self::from_json_str(EMBEDDED_TOOLS_SCHEMA)
    }

    pub fn default_system_prompt() -> &'static str {
        EMBEDDED_SYSTEM_PROMPT
    }

    pub fn from_file(path: impl AsRef<Path>) -> Result<Self, CoreError> {
        let raw = fs::read_to_string(path.as_ref())
            .map_err(|e| CoreError::SchemaLoad(format!("{}: {e}", path.as_ref().display())))?;
        Self::from_json_str(&raw)
    }

    pub fn from_json_str(raw: &str) -> Result<Self, CoreError> {
        let definitions: Vec<ToolDefinition> = serde_json::from_str(raw)
            .map_err(|e| CoreError::SchemaLoad(format!("JSON parse error: {e}")))?;

        let mut by_name = HashMap::with_capacity(definitions.len());
        let mut validators = HashMap::with_capacity(definitions.len());

        for (idx, def) in definitions.iter().enumerate() {
            if by_name.contains_key(&def.name) {
                return Err(CoreError::SchemaLoad(format!(
                    "Trùng tên công cụ: {}",
                    def.name
                )));
            }
            let compiled = JSONSchema::compile(&def.parameters).map_err(|e| {
                CoreError::SchemaLoad(format!("Schema lỗi cho `{}`: {e}", def.name))
            })?;
            by_name.insert(def.name.clone(), idx);
            validators.insert(def.name.clone(), compiled);
        }

        Ok(Self {
            definitions,
            by_name,
            validators,
        })
    }

    pub fn len(&self) -> usize {
        self.definitions.len()
    }

    pub fn is_empty(&self) -> bool {
        self.definitions.is_empty()
    }

    pub fn definitions(&self) -> &[ToolDefinition] {
        &self.definitions
    }

    pub fn get(&self, name: &str) -> Option<&ToolDefinition> {
        self.by_name.get(name).map(|&idx| &self.definitions[idx])
    }

    pub fn validate_call(&self, call: &ToolCall) -> Result<&ToolDefinition, CoreError> {
        let def = self
            .get(&call.name)
            .ok_or_else(|| CoreError::UnknownTool(call.name.clone()))?;
        let validator = self
            .validators
            .get(&call.name)
            .ok_or_else(|| CoreError::UnknownTool(call.name.clone()))?;

        if let Err(errors) = validator.validate(&call.arguments) {
            let details = errors
                .map(|err| err.to_string())
                .collect::<Vec<_>>()
                .join("; ");
            return Err(CoreError::ValidationFailed {
                tool: call.name.clone(),
                details,
            });
        }

        Ok(def)
    }
}
