# Events are archived a year after they took place (see Event#archive!).
class AddArchivedAtToEvents < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_column :events, :archived_at, :datetime
    add_index :events, :archived_at, algorithm: :concurrently
  end
end
