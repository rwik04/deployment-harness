-- Create table_metadata table
CREATE TABLE IF NOT EXISTS table_metadata (
    id SERIAL PRIMARY KEY,
    source_database VARCHAR(255) NOT NULL,  -- To track which source DB this metadata belongs to
    table_name VARCHAR(255) NOT NULL,
    description TEXT NOT NULL,
    schema_info TEXT NOT NULL,  
    sample_data TEXT NOT NULL, 
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    status BOOLEAN DEFAULT FALSE,
    UNIQUE(source_database, table_name)  -- Unique constraint on source + table
);

-- Create indexes for better performance
CREATE INDEX IF NOT EXISTS idx_table_metadata_source_table ON table_metadata(source_database, table_name);
CREATE INDEX IF NOT EXISTS idx_table_metadata_source ON table_metadata(source_database);
CREATE INDEX IF NOT EXISTS idx_table_metadata_updated ON table_metadata(updated_at);

-- Create a function to automatically update the updated_at timestamp
-- Only updates when metadata content (description, schema_info, sample_data) changes
CREATE OR REPLACE FUNCTION update_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
    -- Only update timestamp if metadata content changed (not just status)
    IF (OLD.description IS DISTINCT FROM NEW.description) OR
       (OLD.schema_info IS DISTINCT FROM NEW.schema_info) OR
       (OLD.sample_data IS DISTINCT FROM NEW.sample_data) THEN
        NEW.updated_at = CURRENT_TIMESTAMP;
    END IF;
    RETURN NEW;
END;
$$ language 'plpgsql';

-- Create trigger for automatic timestamp updates
DROP TRIGGER IF EXISTS update_table_metadata_updated_at ON table_metadata;
CREATE TRIGGER update_table_metadata_updated_at
    BEFORE UPDATE ON table_metadata
    FOR EACH ROW
    EXECUTE FUNCTION update_updated_at_column();

-- Create a view for easier querying
CREATE OR REPLACE VIEW table_metadata_summary AS
SELECT 
    source_database,
    table_name,
    description,
    created_at,
    updated_at
FROM table_metadata
ORDER BY source_database, table_name;

-- Grant permissions (optional, for future use)
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO metadata_user;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO metadata_user; 