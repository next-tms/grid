module DataFile
  extend ActiveSupport::Concern

  included { class_attribute :data_file_inode, default: :unknown, instance_accessor: false }

  class_methods do
    def available?
      reconnect_if_replaced
      return false unless File.size?(connection_db_config.database) && releases.table_exists?
      return true if releases.exists?(schema_version: schema.version)

      Rails.logger.warn("#{connection_db_config.database} is not built for schema version #{schema.version}") unless @warned
      @warned = true
      false
    end

    def reconnect_if_replaced
      record = connection_class_for_self
      inode = File.stat(connection_db_config.database).ino if File.exist?(connection_db_config.database)
      return if record.data_file_inode == inode

      reconnect(record) unless record.data_file_inode == :unknown
      record.data_file_inode = inode
    end

    private

    def reconnect(record)
      record.connection_pool.disconnect!
      record.connection_pool.schema_cache.clear!
      [record, *record.descendants].each(&:reset_column_information)
    end
  end
end
