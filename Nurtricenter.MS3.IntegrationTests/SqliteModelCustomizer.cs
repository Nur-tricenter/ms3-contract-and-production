using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.ChangeTracking;
using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.ValueGeneration;
using Nurtricenter.MS3.Core.Aggregates;

namespace Nurtricenter.MS3.IntegrationTests;

internal sealed class SqliteModelCustomizer : ModelCustomizer
{
	public SqliteModelCustomizer(ModelCustomizerDependencies dependencies)
		: base(dependencies)
	{
	}

	public override void Customize(ModelBuilder modelBuilder, DbContext context)
	{
		base.Customize(modelBuilder, context);

		modelBuilder.Entity<DailyProductionOrder>().OwnsMany(o => o.Items, item =>
			item.Property<int>("Id").HasValueGenerator<SequentialIntGenerator>());
	}

	private sealed class SequentialIntGenerator : ValueGenerator<int>
	{
		private static int _last;

		public override bool GeneratesTemporaryValues => false;

		public override int Next(EntityEntry entry) => Interlocked.Increment(ref _last);
	}
}
